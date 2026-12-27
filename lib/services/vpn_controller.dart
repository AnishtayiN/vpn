import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_info.dart';
import '../data/countries.dart';
import '../l10n/strings.dart';
import '../models/engine_state.dart';
import '../models/settings.dart';
import 'app_log.dart';
import 'core_args.dart';
import 'core_errors.dart';
import 'core_update.dart';
import 'country_ping.dart';
import 'license_service.dart';
import 'log_buffer.dart';
import 'exit_pin.dart';
import 'ios_policy.dart';
import 'platform_engine.dart';
import 'remote_config.dart';
import 'secure_store.dart';
import 'socks_probe.dart';
import 'speed.dart';
import 'update_service.dart';
import 'warp.dart';
import 'windows_proxy.dart';
import 'xray_engine.dart';

/// A gateway to redial: the peer address the core should use plus the protocol
/// that produced it. A named shape (rather than an inline record) so that
/// `_fallback ?? _lastExit` has a real type to unify to — two *different*
/// record shapes would collapse to plain `Record` and lose their fields.
typedef Dial = ({String endpoint, String protocol});

class VpnController extends ChangeNotifier {
  VpnController() {
    // Deep services report swallowed failures here (Phase 5.19) so they
    // land in the Diagnostics log instead of vanishing.
    AppLog.sink = _log;
  }

  final engine = PlatformEngine();
  final updates = UpdateService();

  /// Second engine (Android + Windows). Aether keeps working unchanged;
  /// Xray is only started when [VpnSettings.xrayMode] is not [XrayMode.off].
  final xray = XrayEngine();

  /// True while an Xray mode (not Aether) is the active tunnel.
  bool get xrayActive => xray.isRunning;

  /// Single source of truth for which engine a (re)connect takes: Xray
  /// whenever a mode is selected *and* the engine exists on this platform
  /// (Android only), Aether otherwise. Every (re)connect path — [toggle],
  /// [applyAndReconnect] and the watchdog — routes through [reconnect], so
  /// a running Xray tunnel can never silently fall back to Aether.
  /// Pure and unit-testable: [supported] is [XrayEngine.supported] in
  /// production, injected in tests.
  static bool useXrayFor(XrayMode mode, {required bool supported}) =>
      mode != XrayMode.off && supported;

  bool get useXray =>
      useXrayFor(settings.xrayMode, supported: XrayEngine.supported);

  /// The SOCKS listener the dashboard probes go through: the hop's listener
  /// in chain mode, else the tunnel's own. Xray serves its own SOCKS on
  /// [VpnSettings.socksPort] and never runs a chain hop, so the hop port
  /// must never be probed there — a chain setting stored alongside an Xray
  /// mode is inert, not a second listener.
  int get devicePort =>
      useXray ? settings.socksPort : settings.devicePort;

  /// Re-dial on the engine the settings select: Xray when [useXray],
  /// Aether otherwise.
  Future<void> reconnect() => useXray ? connectXray() : connect();

  /// Re-dials the tunnel with the current settings — the country picker's
  /// "apply now" path. Unlike [reconnect] (the watchdog's re-dial of a dead
  /// tunnel, which only fires while nothing is connected), this stops a live
  /// tunnel first: connect() assumes a stopped engine, so calling it while
  /// connected would start a second attempt on top of the running one.
  Future<void> redial() async {
    if (snapshot.isActive || busy) {
      await disconnect();
    }
    await reconnect();
  }

  VpnSettings settings = VpnSettings();
  EngineSnapshot snapshot = const EngineSnapshot();

  /// Last real ping measured per exit country (see [CountryPingStore]).
  /// The country picker reads this; the exit probes below are the only
  /// writers, and only with a country and a round trip measured together.
  final countryPings = CountryPingStore();
  UpdateInfo? update;

  /// Server-driven config (announcement, changelog override, core-only
  /// versions, flags) — cached at boot, refreshed in the background.
  RemoteConfig get remoteConfig => RemoteConfigService.instance.current;

  /// "What's new" state: true on the first launch after an update,
  /// until dismissed. [whatsNewNotes] is the text to show (remote
  /// changelog override first, then the stored release notes).
  bool whatsNewPending = false;
  String whatsNewNotes = '';

  /// The release the installed tunnel cores belong to (Windows
  /// core-only updates). Empty until a core refresh lands.
  String _coreVersion = '';
  String get coreVersion => _coreVersion;

  /// The pending release may be applied as a core-only refresh
  /// (declared by its manifest or the remote config) — Windows only.
  bool get coreOnlyUpdate {
    final info = update;
    if (info == null || !info.available || !Platform.isWindows) return false;
    return (info.manifest?.isCoreOnlyFor(info.latest) ?? false) ||
        remoteConfig.isCoreOnly(info.latest);
  }

  /// The announcement to show on the connect page, or null when there
  /// is none / it was dismissed.
  String? get announcementText {
    final cfg = remoteConfig;
    final key = cfg.announcementKey;
    if (key == null || key == _dismissedAnnouncement) return null;
    return cfg.announcement;
  }

  String? _dismissedAnnouncement;

  final _logBuffer = LogBuffer();

  /// Phase 7.6: log lines live in [LogBuffer]; only [logTick] listeners
  /// (the diagnostics page) rebuild when a line lands — a log line must
  /// not rebuild the theme, the drawer, or the hidden pages.
  List<LogLine> get logs => _logBuffer.lines;
  final logTick = ValueNotifier<int>(0);
  final apps = <Map<String, String>>[];
  bool busy = false;
  bool downloading = false;
  double downloadProgress = 0;
  bool downloadFailed = false;
  bool installStarted = false;

  /// 0..100 for the update progress bar.
  int get downloadPercent => (downloadProgress.clamp(0.0, 1.0) * 100).round();
  String? downloadedPath;
  String? toast;
  String? lanEndpoint;
  String? lanUser;
  String? lanPass;

  /// Windows only: is this instance elevated, and which TUN bridge is carrying
  /// the device VPN. Both feed the Diagnostics page and the "run as
  /// Administrator" affordance, so the user can see *why* a full device VPN is
  /// or is not up instead of guessing from one sentence.
  bool elevated = false;
  String windowsLabel = '';

  // ── exit-country search ───────────────────────────────────────────────────
  // The tunnel core chooses its own gateway, so the exit country cannot be
  // requested up front. Instead the app dials, looks the exit IP up and — when
  // it lands somewhere the user does not want (Iran, by default) — tears the
  // tunnel down and dials again on a different carrier. [_exitTries] counts
  // those re-dials, [_rejectedExits] remembers what has already been seen so
  // the status line says something useful, and [_fallback] keeps the last
  // rejected-but-working tunnel so "connect with the Iran IP" is one tap
  // instead of a fresh scan.

  /// Exit facts of the most recent tunnel, kept across a re-dial.
  ({String ip, String country, String endpoint, String protocol})? _lastExit;

  int _exitTries = 0;

  /// Consecutive dashboard exit refreshes that answered with neither an IP
  /// nor a country. One empty answer is a transient lookup failure and keeps
  /// the last exit on screen; three in a row (~60 s) means the exit is
  /// genuinely unknown, and the card is cleared instead of showing a stale
  /// flag/IP from a tunnel that may no longer exist.
  int _emptyExitProbes = 0;

  final Map<String, int> _rejectedExits = {};
  DateTime? _exitSearchSince;
  Dial? _fallback;

  /// "Connect with the Iran IP" was chosen while a search was still in flight.
  /// The running attempt is left alone (stopping it mid-dial would fight the
  /// engine); the next pass dials the gateway that already produced that exit.
  Dial? _pendingDial;

  /// Set while the app is waiting for the user to answer the "keep looking or
  /// take the Iran IP?" question. The UI shows the dialog from this flag.
  bool exitPrompt = false;
  String exitPromptBody = '';
  Timer? _promptTimer;
  int _promptAsks = 0;

  /// True when the exit rule is actually in force: on, and not paused by the
  /// one-tap "connect with the Iran IP" answer. Uses the *effective* rule:
  /// a picked Tor exit country counts as a rule even when the stored filter
  /// is off (see VpnSettings.effectiveExitFilter).
  bool get exitRuleEnforced =>
      !settings.exitRulePaused &&
      settings.effectiveExitFilter != ExitFilter.off;

  /// True when the connection is a standalone Psiphon-only or Tor-only mode
  /// (plain Psiphon/Tor, no WARP underneath).
  bool get standaloneHopActive => settings.isStandaloneHop;

  /// True when a standalone mode is selected but the bundled core is not a
  /// version in which Psiphon/Tor are verified to exist (2.3.0 only — see
  /// CoreLaunch.standaloneHopVerified). The UI shows the warning; the mode
  /// stays selectable so it can be tested on a real device.
  bool get standaloneHopUnverified =>
      standaloneHopActive && !CoreLaunch.standaloneHopVerified;

  /// True while the user's rule is remembered but deliberately not enforced.
  bool get exitRulePaused => settings.exitRulePaused;

  /// True when a matching exit country is required before a tunnel is accepted.
  bool get exitFilterActive => exitRuleEnforced && _wantUp && !_userDisconnect;

  /// Human-readable rule, e.g. "Germany → any country except Iran".
  /// Describes the *effective* rule, so a picked Tor exit country shows up
  /// here as the country it enforces instead of the stored filter's "any".
  String get exitFilterLabel {
    final f = settings.effectiveExitFilter;
    if (f == ExitFilter.off) return s.exitAny;
    String names(List<String> codes) => codes
        .map((c) => countryLabel(c, fa: s.isFa))
        .join(s.isFa ? '، ' : ', ');
    final want = names(settings.effectiveExitPreferred);
    final blocked = names(settings.effectiveExitBlocked);
    if (f == ExitFilter.nonIran) {
      return blocked.isEmpty ? s.exitAny : '${s.exitAnyExcept} $blocked';
    }
    return blocked.isEmpty ? want : '$want → ${s.exitAnyExcept} $blocked';
  }

  /// Status line shown while the search runs.
  String get exitSearchStatus {
    final seen = _rejectedExits.entries
        .map((e) =>
            '${countryLabel(e.key, fa: s.isFa)}${e.value > 1 ? ' ×${e.value}' : ''}')
        .join(s.isFa ? '، ' : ', ');
    return s.exitSearching(
      exitFilterLabel,
      seen,
      _exitTries,
      settings.exitMaxTries,
    );
  }

  /// Mandatory-update state. When a release newer than this build is
  /// published, the tunnel is refused and the UI switches to the update
  /// screen — an old build must not keep carrying traffic after the new one
  /// ships. The state is persisted, so starting the app offline cannot
  /// resurrect a version that has already been retired.
  bool _outdated = false;
  String _outdatedVersion = '';
  String _outdatedNotes = '';
  String? _outdatedUrl;
  DateTime? _lastReleaseCheck;

  /// The release feed is polled this often while the app runs.
  static const _updateInterval = Duration(minutes: 5);

  /// Minimum gap between two *network* release checks.
  static const _minCheckGap = Duration(seconds: 45);
  static const _forceUpdateKey = 'forceUpdate';
  static const _coreVersionKey = 'core.version';
  static const _whatsNewSeenKey = 'whatsNew.seenVersion';
  static const _whatsNewCoreSeenKey = 'whatsNew.coreSeenVersion';
  static const _whatsNewNotesKey = 'whatsNew.notes';
  static const _announcementDismissedKey = 'announcement.dismissedKey';

  /// How long the core gets to relocate itself when it already knows the exit
  /// rule (`AETHER_EXIT_LOC`). Waiting is cheaper than a teardown + rescan.
  static const exitCoreGrace = Duration(seconds: 20);

  /// Live throughput, computed from whatever byte counters the engine has:
  /// Android publishes the bridge's own through JNI, Windows parses the core's
  /// `--stats` line. See [RateMeter].
  final rate = RateMeter();

  Timer? _updateTimer;
  Timer? _statsTimer;

  /// Generation whose dashboard (stats poller + uptime clock) is running.
  /// The dashboard starts when the *engine* reports connected — before the
  /// exit probe decides acceptance — so rate/duration/totals are live while
  /// the exit IP is still being detected (the v1.10.1 bug: a slow HTTPS geo
  /// lookup through a Psiphon hop froze the whole card for ~25 s).
  int _dashboardGen = -1;
  Timer? _clock;
  Timer? _watchdogTimer;
  // Set while the watchdog (not the user) re-enters reconnect(): the exit search
  // must resume with its counter intact or exitMaxTries is never reached.
  bool _watchdogResume = false;
  StreamSubscription? _events;
  StreamSubscription? _winLogs;
  bool _wantUp = false;
  bool _userDisconnect = false;

  /// Generation counter (M6): every toggle / cancel / disconnect starts a new
  /// generation. Async connect attempts capture the generation they started
  /// in; their stale `_set` calls are dropped once a newer generation exists,
  /// so a cancelled attempt can never land the orb on error afterwards.
  int _generation = 0;

  /// Phase 4 single-flight latches. [busy] used to be set only after
  /// the async release/license gates (up to ~20 s), so two taps ran
  /// two attempt loops fighting over ports and routes. The connect
  /// latch is claimed synchronously — before any await — and shared
  /// by Aether and Xray, so the two engines can never race either.
  /// A second call returns the in-flight future instead of starting
  /// a rival attempt. Teardown gets the same treatment: two
  /// disconnects (user + force-update, say) share one teardown.
  Future<void>? _connectInFlight;
  Future<void>? _teardownInFlight;

  /// Which generation owns [busy]. A superseded attempt finishing
  /// late must not clear the busy flag of the disconnect/connect
  /// that replaced it.
  int _busyOwner = 0;

  /// True while [toggle] is inside its license gate: a second tap
  /// there is a double-tap, not a cancel (the cancel path opens
  /// once the attempt itself is running and [busy] is claimed).
  bool _toggleGateBusy = false;

  /// An attempt is stale when a newer generation exists (cancel /
  /// disconnect / re-dial) or the user no longer wants the tunnel
  /// up. Attempt loops check this, not [_wantUp] alone: a cancelled
  /// attempt whose successor set [_wantUp] back to true must still
  /// abort instead of fighting its replacement.
  bool _stale(int gen) => gen != _generation || !_wantUp;

  /// Claims the connect latch synchronously and runs [body] as
  /// generation `gen`. [busy] is owned by this generation until the
  /// body settles.
  Future<void> _claimConnect(Future<void> Function(int gen) body) {
    final inFlight = _connectInFlight;
    if (inFlight != null) return inFlight;
    final gen = ++_generation;
    _busyOwner = gen;
    busy = true;
    notifyListeners();
    late final Future<void> future;
    future = () async {
      try {
        // Never start on top of a teardown still running. Its
        // failure is reported to its own caller, not this connect.
        try {
          await _teardownInFlight;
        } catch (_) {}
        await body(gen);
      } finally {
        if (_busyOwner == gen) busy = false;
        if (identical(_connectInFlight, future)) _connectInFlight = null;
        notifyListeners();
      }
    }();
    _connectInFlight = future;
    return future;
  }

  /// Claims the teardown latch synchronously; see [_claimConnect].
  /// Deliberately does NOT wait for an in-flight connect: the
  /// generation bump makes that attempt abort at its next check,
  /// and waiting would deadlock when the teardown was triggered
  /// from inside the connect's own release gate (force-update).
  Future<void> _claimTeardown(Future<void> Function() body) {
    final inFlight = _teardownInFlight;
    if (inFlight != null) return inFlight;
    final gen = ++_generation;
    _busyOwner = gen;
    busy = true;
    late final Future<void> future;
    future = () async {
      try {
        await body();
      } finally {
        if (_busyOwner == gen) busy = false;
        if (identical(_teardownInFlight, future)) _teardownInFlight = null;
        notifyListeners();
      }
    }();
    _teardownInFlight = future;
    return future;
  }

  /// Whether "keep searching" must restart the exit search instead
  /// of just re-arming the prompt timer. After max-tries exhaustion
  /// nothing is running ([busy] false, phase error) but [_wantUp]
  /// stays true for the watchdog — the old `!busy && !_wantUp`
  /// test therefore never restarted and the button was dead.
  /// Pure, for unit tests.
  static bool exitSearchNeedsRestart({
    required bool busy,
    required bool wantUp,
    required EnginePhase phase,
  }) =>
      !busy && (!wantUp || phase == EnginePhase.error);

  /// Parses the persisted settings blob, or null when there is none
  /// or it is corrupt. Phase 4: boot used to `jsonDecode` unguarded,
  /// so one corrupt write bricked every launch. Pure, for tests.
  static VpnSettings? tryParseSettings(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return VpnSettings.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  /// True while a license re-check is actually running, so the orb can show a
  /// brief "checking…" state instead of hanging silently (M1).
  bool licenseChecking = false;

  /// Ticks once a second while connected. Only the uptime text listens to
  /// this (m24) — the old 1s `notifyListeners()` rebuilt the whole
  /// IndexedStack every second while connected.
  final uptimeTick = ValueNotifier<int>(0);
  int _watchdogTries = 0;
  DateTime? _lastHealthy;

  S get s {
    final sys = PlatformDispatcher.instance.locale.languageCode;
    final code = settings.language == LanguageChoice.system
        ? sys
        : settings.language.name;
    return S(code == 'fa' ? 'fa' : 'en');
  }

  bool get rtl => s.isFa;

  /// Public hook for app-level listeners (main.dart) to rebuild the shell when
  /// the license plan changes (e.g. trial → paid approved from the bot).
  void notifyLicenseChanged() => notifyListeners();

  Future<void> boot() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('settings');
    final parsed = tryParseSettings(raw);
    if (parsed != null) {
      settings = parsed;
    } else if (raw != null && raw.isNotEmpty) {
      // Corrupt settings must not brick boot (Phase 4): fall back to
      // defaults and clear the bad blob so the next launch is clean
      // and the next persist() writes a valid one.
      _log('settings were corrupt — reset to defaults');
      await prefs.remove('settings');
    }
    // Chain-proxy secrets migration/hydration, exactly once at boot
    // (Phase 5.4) — fromJson is a pure parse now.
    if (settings.xrayChainProxies.isNotEmpty) {
      unawaited(VpnSettings.migrateChainProxiesOnLoad(settings));
    }
    // The Tor upstream password lives in secure storage; the blob only
    // carries the redacted descriptor.
    if (settings.torUpstreamProxy.isNotEmpty) {
      unawaited(VpnSettings.hydrateTorUpstream(settings));
    }
    if (Platform.isIOS) IosPolicy.normalize(settings);
    // Xray runs on Android and Windows; iOS has no Xray build, so a stale
    // xrayMode stored on another device must never survive there.
    if (Platform.isIOS) settings.xrayMode = XrayMode.off;
    xray.onLog = _log;
    xray.onUnexpectedExit = () {
      if (_wantUp && !_userDisconnect) unawaited(engine.engageKillSwitch());
    };
    // Last real pings per exit country, for the country picker.
    await countryPings.load();
    // Remote config: cached copy first (offline-safe from the first
    // frame), refreshed in the background when stale.
    await RemoteConfigService.instance.load();
    unawaited(RemoteConfigService.instance.refresh().then((changed) {
      if (changed) notifyListeners();
    }));
    _coreVersion = prefs.getString(_coreVersionKey) ?? '';
    _dismissedAnnouncement = prefs.getString(_announcementDismissedKey);
    await _initWhatsNew(prefs);
    _events = engine.events().listen(_onEvent, onError: (_) {});
    if (Platform.isWindows) {
      // Phase 3.7: a crash may have left xray.json (WARP private key /
      // Worker UUID) on disk — delete it at startup.
      unawaited(XrayEngine.deleteStaleWindowsConfig());
      _winLogs = WindowsEngine.instance.logs.listen((line) => _log(line));
      unawaited(_refreshWindowsFacts());
      // Self-heal: a run that ended hard (window closed, crash) cannot
      // clean up after itself, so it may leave the system proxy pointing at
      // our dead listener. Undo any leftover that is unambiguously ours.
      // The proxy is set with the *device* port (the hop's listener in
      // chain mode), never the raw SOCKS port — heal that one, plus every
      // other loopback listener the app can point the proxy at.
      unawaited(WindowsSystemProxy.instance.restore(
        ourPort: settings.devicePort,
        ourPorts: {
          settings.socksPort,
          settings.httpProxyPort,
          settings.hopPort,
          settings.hopHttpPort,
        },
      ));
      // Same self-heal for the kill switch: a hard-killed run may have
      // left the firewall blocking outbound. The snapshot file is the
      // anchor; no snapshot → nothing of ours is in force.
      unawaited(engine.sweepKillSwitch());
    }
    unawaited(engine.installedApps().then((list) {
      apps
        ..clear()
        ..addAll(list);
      notifyListeners();
    }).catchError((e) {
      // A missing/failed app list must not leave the page empty forever
      // without a trace: keep the last list and record the failure.
      _log('installed apps: $e');
    }));
    if (!Platform.isIOS) await _restoreForceUpdate(prefs);
    // Hand the native side the retired flag before anything can start a
    // tunnel behind the UI's back (Quick Settings tile, boot receiver).
    await engine.saveNativePrefs(settings, blocked: _outdated);
    notifyListeners();
    // The mandatory gate runs regardless of the "automatic checks" preference:
    // a published release has to reach every running app.
    unawaited(refreshUpdate(force: true));
    // Load the cached license so the gate works offline from the first tap.
    await LicenseService.instance.load();
    notifyListeners(); // rebuild: the license gate decides on the loaded state
    _updateTimer = Timer.periodic(_updateInterval, (_) {
      if (settings.autoUpdate) unawaited(refreshUpdate());
    });
    if (Platform.isIOS) await syncNativeState();
    if (settings.autoConnect && !blocked && !snapshot.isActive) {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await toggle();
    }
  }

  /// A packet tunnel outlives the Flutter process. Reattach on launch/resume
  /// instead of automatically starting a second tunnel or showing a stale orb.
  Future<void> syncNativeState() async {
    if (!Platform.isIOS || busy) return;
    try {
      final status = await engine.status();
      _onEvent({...status, 'type': 'status'});
      if (status['phase'] == 'connected') {
        final port = status['socksPort'];
        if (port is int && port >= 1024 && port <= 65535) {
          settings.socksPort = port;
        }
        _wantUp = true;
        _userDisconnect = false;
        _startStats();
        _startUptimeClock();
      }
    } catch (e) {
      _log('iOS status: $e');
    }
  }

  Future<void> persist() async {
    if (Platform.isIOS) IosPolicy.normalize(settings);
    // Finding 8: chain-proxy links carry credentials, so their secrets
    // are written to secure storage (keyed by proxy id) BEFORE the
    // settings blob is saved — the blob itself only ever holds the
    // non-secret descriptors (see ChainProxy.toJson). Removed proxies'
    // secrets are pruned at the same time.
    final torUpstreamSaved = await VpnSettings.saveTorUpstream(settings);
    if (!torUpstreamSaved) {
      _log('persist aborted: secure storage refused the Tor upstream proxy');
      toast = s.chainSecretSaveFailed;
      notifyListeners();
      return;
    }
    final failedSecrets =
        await VpnSettings.saveChainSecrets(settings.xrayChainProxies);
    if (failedSecrets.isNotEmpty) {
      // Writing the stripped blob now would silently drop those proxy
      // credentials on the next launch (Phase 5.19). Keep the old blob,
      // tell the user, and let a later persist retry.
      _log('persist aborted: secure storage refused '
          '${failedSecrets.length} chain-proxy link(s)');
      toast = s.chainSecretSaveFailed;
      notifyListeners();
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('settings', jsonEncode(settings.toJson()));
    await engine.saveNativePrefs(settings);
    notifyListeners();
  }

  /// True while this build must not be used: a newer release exists.
  bool get blocked => _outdated;

  /// Version the user has to install (falls back to the running version so the
  /// screen always has something to show).
  String get blockedVersion =>
      _outdatedVersion.isNotEmpty ? _outdatedVersion : (update?.latest ?? '');

  String get runningVersion => update?.current ?? AppInfo.version;

  String get blockedNotes =>
      _outdatedNotes.isNotEmpty ? _outdatedNotes : (update?.notes ?? '');

  String? get blockedUrl => _outdatedUrl ?? update?.htmlUrl;

  /// The release feed could not be reached on the last attempt.
  bool get releaseCheckFailed => update?.checkFailed == true;

  /// Checks the release feed and, when a newer build exists, takes this one out
  /// of service immediately: the tunnel is torn down and connecting is refused
  /// until the new version is installed.
  Future<void> refreshUpdate({bool force = false}) async {
    // Android/Windows releases must never retire a TestFlight build.
    if (Platform.isIOS) return;
    final now = DateTime.now();
    final last = _lastReleaseCheck;
    if (!force && last != null && now.difference(last) < _minCheckGap) {
      return; // never hammer the update check
    }
    _lastReleaseCheck = now;
    // Remote config rides the same cadence (its own 1 h TTL applies).
    unawaited(RemoteConfigService.instance.refresh().then((changed) {
      if (changed) notifyListeners();
    }));
    final info = await updates.check();
    update = info;
    if (!info.checkFailed) {
      // Remember this release's changelog on disk: after the user
      // installs it, the "what's new" notice reads it back even
      // offline. Keyed by version, pruned to the last few.
      await _storeReleaseNotes(info);
      // A pending notice armed at boot before any check ran may have
      // no text yet (manual update via Telegram): fill it now.
      if (whatsNewPending && whatsNewNotes.isEmpty) {
        whatsNewNotes = await _notesFor(AppInfo.version);
      }
      // A core-only release whose cores are already refreshed is not
      // an outdated build: the app code is unchanged by definition
      // (verified at apply time), so the gate's intent — no old app
      // code against new releases — is preserved. Any release that
      // changes app code still blocks exactly as before.
      final coresCurrent = info.available &&
          coreOnlyUpdate &&
          _coreVersion == info.latest;
      // Remote-config override (Phase 4): the admin can pause the
      // force-update gate server-side (`/appconfig` flags
      // {"forceUpdatePaused": true}) when a release turns out bad,
      // instead of every client staying retired until a newer
      // release ships. Default off — behaviour is unchanged until
      // the flag is set. (Staged rollout percent needs a numeric
      // config field the Worker does not sanitize yet.)
      final paused = remoteConfig.flag('forceUpdatePaused');
      if (paused && info.available) {
        _log('force-update paused by remote config');
      }
      if (info.available && !coresCurrent && !paused) {
        _outdated = true;
        _outdatedVersion = info.latest ?? '';
        _outdatedNotes = info.notes;
        _outdatedUrl = info.htmlUrl;
      } else {
        _outdated = false;
        _outdatedVersion = '';
        _outdatedNotes = '';
        _outdatedUrl = null;
        if (coresCurrent) _armWhatsNew(info);
      }
      await _persistForceUpdate();
      await engine.saveNativePrefs(settings, blocked: _outdated);
    }
    notifyListeners();
    if (!blocked) return;
    _log('release ${blockedVersion.isEmpty ? '?' : blockedVersion} published — '
        'version ${update?.current ?? AppInfo.version} is out of date');
    if (snapshot.isActive || busy) await disconnect();
    if (settings.autoDownload && !downloading && update?.available == true) {
      final wifi = await engine.isWifi();
      if (wifi) unawaited(downloadUpdate());
    }
  }

  /// Blocks a connect attempt while a newer release exists.
  Future<bool> _releaseGate() async {
    await refreshUpdate();
    return blocked;
  }

  Future<void> _restoreForceUpdate(SharedPreferences prefs) async {
    final raw = prefs.getString(_forceUpdateKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      // The notice only applies while this build is older than the release it
      // points at. Once the user installs that release, the stale note must not
      // block the very version it announced (first run after the update, even
      // offline, must already be usable).
      final target = '${json['version'] ?? ''}';
      if (target.isNotEmpty &&
          !UpdateService.isNewer(target, AppInfo.version)) {
        await prefs.remove(_forceUpdateKey);
        return;
      }
      _outdated = true;
      _outdatedVersion = target;
      _outdatedNotes = '${json['notes'] ?? ''}';
      final url = '${json['url'] ?? ''}';
      _outdatedUrl = url.isEmpty ? null : url;
      _log(
          'stored update notice: v${_outdatedVersion.isEmpty ? '?' : _outdatedVersion}');
    } catch (_) {
      await prefs.remove(_forceUpdateKey);
    }
  }

  Future<void> _persistForceUpdate() async {
    final prefs = await SharedPreferences.getInstance();
    if (!_outdated) {
      await prefs.remove(_forceUpdateKey);
      return;
    }
    await prefs.setString(
      _forceUpdateKey,
      jsonEncode({
        'version': _outdatedVersion,
        'notes': _outdatedNotes,
        'url': _outdatedUrl ?? AppInfo.telegramUrl,
        'running': AppInfo.version,
      }),
    );
  }

  // ── what's new + announcement ─────────────────────────────────────

  /// First-launch-after-update detection: a stored seen-version that
  /// differs from the running one arms the notice. A fresh install
  /// (nothing stored) just records the version — no dialog.
  Future<void> _initWhatsNew(SharedPreferences prefs) async {
    _whatsNewCoreSeen = prefs.getString(_whatsNewCoreSeenKey) ?? '';
    final seen = prefs.getString(_whatsNewSeenKey);
    if (seen == null) {
      await prefs.setString(_whatsNewSeenKey, AppInfo.version);
      return;
    }
    if (seen != AppInfo.version) {
      whatsNewPending = true;
      whatsNewNotes = await _notesFor(AppInfo.version, prefs: prefs);
    }
  }

  /// Arms the notice after a core-only refresh (the app version did
  /// not change, so [_initWhatsNew] cannot see it). Guarded by the
  /// core version the notice was last shown for, so the periodic
  /// update check cannot re-arm it after dismissal.
  void _armWhatsNew(UpdateInfo info) {
    if (whatsNewPending) return;
    if (_coreVersion.isEmpty || _coreVersion == _whatsNewCoreSeen) return;
    whatsNewPending = true;
    whatsNewNotes = remoteConfig.changelog ??
        ReleaseNotes.userNotes(info.notes);
  }

  String _whatsNewCoreSeen = '';

  Future<void> dismissWhatsNew() async {
    whatsNewPending = false;
    _whatsNewCoreSeen = _coreVersion;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_whatsNewSeenKey, AppInfo.version);
    await prefs.setString(_whatsNewCoreSeenKey, _coreVersion);
    notifyListeners();
  }

  Future<void> dismissAnnouncement() async {
    _dismissedAnnouncement = remoteConfig.announcementKey;
    final prefs = await SharedPreferences.getInstance();
    if (_dismissedAnnouncement != null) {
      await prefs.setString(
          _announcementDismissedKey, _dismissedAnnouncement!);
    }
    notifyListeners();
  }

  /// Stores the extracted changelog for the release a check just saw,
  /// so the post-install notice works offline. Keeps the newest 4.
  Future<void> _storeReleaseNotes(UpdateInfo info) async {
    final version = info.latest;
    if (version == null || version.isEmpty) return;
    final notes = ReleaseNotes.userNotes(info.notes);
    if (notes.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_whatsNewNotesKey);
      final map = <String, String>{};
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) => map['$k'] = '$v');
        }
      }
      map[version] = notes;
      final pruned = pruneReleaseNotes(map);
      await prefs.setString(_whatsNewNotesKey, jsonEncode(pruned));
    } catch (e) {
      AppLog.report('controller.storeReleaseNotes', e);
    }
  }

  /// Keeps the [keep] highest semvers in a version→notes map (Phase
  /// 5.8). Pruning by insertion order dropped the newest notes whenever
  /// an older release was re-stored after a newer one. Pure, for tests.
  static Map<String, String> pruneReleaseNotes(
    Map<String, String> notes, {
    int keep = 4,
  }) {
    if (notes.length <= keep) return Map.of(notes);
    final versions = notes.keys.toList()
      ..sort(UpdateService.compareVersions);
    return {
      for (final v in versions.sublist(versions.length - keep)) v: notes[v]!,
    };
  }

  /// The changelog text for [version]: remote override first, then
  /// the stored release notes, then the live check's notes when they
  /// are for this version.
  Future<String> _notesFor(String version, {SharedPreferences? prefs}) async {
    final override = remoteConfig.changelog;
    if (override != null && override.isNotEmpty) return override;
    try {
      final p = prefs ?? await SharedPreferences.getInstance();
      final raw = p.getString(_whatsNewNotesKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded[version] is String) {
          return decoded[version] as String;
        }
      }
    } catch (e) {
      AppLog.report('controller.notesFor', e);
    }
    final info = update;
    if (info != null && info.latest == version) {
      return ReleaseNotes.userNotes(info.notes);
    }
    return '';
  }

  Future<void> openUpdate() async {
    // All user-facing update links point to Telegram — even though version check is from GitHub.
    final info = update;
    if (info == null) {
      final fallback = _outdatedUrl ?? AppInfo.telegramUrl;
      await launchUrl(Uri.parse(fallback),
          mode: LaunchMode.externalApplication);
      return;
    }
    await downloadUpdate();
    if (downloadedPath == null) {
      // htmlUrl is now Telegram URL (see UpdateService), so this opens Telegram channel.
      final target = info.htmlUrl ?? _outdatedUrl ?? AppInfo.telegramUrl;
      await launchUrl(Uri.parse(target), mode: LaunchMode.externalApplication);
    }
  }

  /// Windows core-only refresh: download the portable zip (hash-verified
  /// like every update), replace just the tunnel core files in place,
  /// and unblock — no installer run, settings untouched. Returns true
  /// when the update was handled here; false falls back to the full
  /// installer (the zip turned out to change app files after all).
  Future<bool> _downloadCoreUpdate(UpdateInfo info) async {
    if (snapshot.isActive || busy) {
      // Core files are locked while the tunnel runs.
      toast = s.coreUpdateBusy;
      notifyListeners();
      return true;
    }
    downloading = true;
    downloadProgress = 0;
    downloadFailed = false;
    installStarted = false;
    notifyListeners();
    try {
      final file = await updates.download(
        url: info.zipUrl!,
        expectedSha256: info.zipSha256,
        onProgress: (p) {
          downloadProgress = p;
          notifyListeners();
        },
      );
      final installDir = File(Platform.resolvedExecutable).parent.path;
      final result = await CoreUpdater(onLog: _log)
          .applyZip(zipFile: file, installDir: installDir);
      switch (result.outcome) {
        case CoreUpdateOutcome.applied:
          _coreVersion = info.latest ?? '';
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_coreVersionKey, _coreVersion);
          downloadedPath = file.path;
          _log('core-only update applied: v$_coreVersion '
              '(${result.changed.join(', ')})');
          // Re-check: with the cores current the gate lifts and the
          // what's-new notice arms.
          await refreshUpdate(force: true);
          toast = s.coreUpdateDone;
          return true;
        case CoreUpdateOutcome.notCoreOnly:
          _log('core-only update refused (app files differ) — '
              'falling back to the full installer');
          return false;
        case CoreUpdateOutcome.failed:
          _log('core-only update failed: ${result.error}');
          downloadFailed = true;
          toast = s.coreUpdateFailed;
          return true;
      }
    } catch (e) {
      _log('core-only update download failed: $e');
      downloadFailed = true;
      toast = s.updateDownloadFailed;
      return true;
    } finally {
      downloading = false;
      notifyListeners();
    }
  }

  Future<void> downloadUpdate() async {
    if (Platform.isIOS) return;
    final info = update;
    if (info == null || downloading) return;
    // A declared core-only release on Windows refreshes just the core
    // files from the portable zip; anything else takes the installer.
    if (coreOnlyUpdate && info.zipUrl != null) {
      if (await _downloadCoreUpdate(info)) return;
    }
    final url = Platform.isAndroid ? info.apkUrl : info.exeUrl;
    final sha = Platform.isAndroid ? info.apkSha256 : info.exeSha256;
    if (url == null) {
      // No direct asset — open Telegram channel where new build is published.
      final target = info.htmlUrl ?? _outdatedUrl ?? AppInfo.telegramUrl;
      await launchUrl(Uri.parse(target), mode: LaunchMode.externalApplication);
      return;
    }
    downloading = true;
    downloadProgress = 0;
    downloadFailed = false;
    installStarted = false;
    notifyListeners();
    try {
      final file = await updates.download(
        url: url,
        expectedSha256: sha,
        onProgress: (p) {
          downloadProgress = p;
          notifyListeners();
        },
      );
      downloadedPath = file.path;
      if (Platform.isAndroid) {
        final same = await engine.verifyApk(file.path);
        if (!same) {
          await file.delete();
          throw const FileSystemException('APK signing certificate mismatch');
        }
      }
      installStarted = true;
      notifyListeners();
      await engine.installUpdate(file.path);
    } catch (e) {
      _log('update download failed: $e');
      downloadFailed = true;
      toast = s.updateDownloadFailed;
      // Stay on the update screen so the user can just tap the button again;
      // the Telegram channel stays available elsewhere on the page.
    } finally {
      downloading = false;
      notifyListeners();
    }
  }

  /// Cached license verdict for [toggle]: re-checks against the Worker only
  /// when the last check is stale (>10 min), the license is near expiry
  /// (<1 day left), or no check has ever run. While a real check runs,
  /// [licenseChecking] is true so the UI can show a brief "checking…" state.
  Future<bool> _licenseOk() async {
    final lic = LicenseService.instance;
    final last = lic.lastCheckedAt;
    final fresh = last != null &&
        DateTime.now().toUtc().difference(last) <
            const Duration(minutes: 10);
    final farFromExpiry = lic.expiresAt == null ||
        lic.expiresAt!.difference(DateTime.now().toUtc()) >
            const Duration(days: 1);
    if (fresh && farFromExpiry && lic.key != null) return lic.isActive;
    licenseChecking = true;
    notifyListeners();
    try {
      return await lic.check();
    } finally {
      licenseChecking = false;
      notifyListeners();
    }
  }

  Future<void> toggle() async {
    // A second tap while the license gate is still running is a
    // double-tap, not a cancel: without this, both taps passed the
    // gate and the second one cancelled the first one's connect
    // (Phase 4). The guard lifts before dispatch, so cancelling a
    // running attempt still works.
    if (_toggleGateBusy) return;
    _toggleGateBusy = true;
    try {
      if (blocked) {
        toast = s.updateRequiredHeadline;
        notifyListeners();
        unawaited(refreshUpdate());
        return;
      }
      // License gate: connecting requires an active (or graced) license.
      // The verdict is cached (M1): a fresh check (<10 min) or a license far
      // from expiry is trusted without another 15s network round-trip on
      // every orb tap.
      if (snapshot.phase != EnginePhase.connected && !(await _licenseOk())) {
        toast = LicenseService.instance.lastError == 'session-revoked'
            ? s.sessionRevokedToast
            : s.licenseRequiredToast;
        notifyListeners();
        return;
      }
    } finally {
      _toggleGateBusy = false;
    }
    if (snapshot.phase == EnginePhase.connected ||
        snapshot.phase == EnginePhase.error ||
        snapshot.phase == EnginePhase.disconnecting) {
      await disconnect();
      return;
    }
    // Xray modes (Android only) take their own path: the config is built
    // from secure storage + settings and handed to the native Xray core.
    // Aether's ladder, exit search and watchdog do not apply there.
    if (useXray) {
      // busy: an attempt is in flight but the core is not up yet —
      // this tap cancels it instead of rejoining its future.
      if (xrayActive || busy) {
        await disconnectXray();
      } else {
        await connectXray();
      }
      return;
    }
    // Any mid-flight state cancels the in-flight attempt so the orb never
    // becomes a dead spinner: the native/engine stop unwinds the pipeline.
    // The cancel starts a new generation (M6): the in-flight attempt's late
    // writes are dropped, and the stop's own completion only publishes the
    // disconnected snapshot if nothing newer has started since.
    if (snapshot.isActive || busy) {
      final gen = ++_generation;
      _wantUp = false;
      _userDisconnect = true;
      _watchdogTimer?.cancel();
      _clearExitPrompt();
      _exitSearchSince = null;
      _set(snapshot.copyWith(
          phase: EnginePhase.disconnecting, message: s.disconnecting));
      unawaited(engine.stop().whenComplete(() {
        if (gen == _generation) _set(const EngineSnapshot());
      }));
      return;
    }
    await reconnect();
  }

  /// True when the exit rule is enforced inside the core as well, which is the
  /// only case where waiting can replace re-dialling.
  bool get _coreEnforcesExit =>
      settings.coreExitLoc && CoreLaunch.exitLoc(settings) != null;

  /// Waits for the core to relocate the tunnel to an acceptable exit.
  ///
  /// `AETHER_EXIT_LOC` is checked by the core before the SOCKS listener opens
  /// and every minute after, so a tunnel that came up in the wrong country is a
  /// tunnel the core is already about to replace. Polling the exit through the
  /// proxy costs one HTTPS request; a teardown plus a fresh scan costs seconds.
  Future<({String ip, String country, String colo, int pingMs})?>
      _awaitCoreRelocation(VpnSettings st, int gen) async {
    if (!_coreEnforcesExit) return null;
    final deadline = DateTime.now().add(exitCoreGrace);
    while (DateTime.now().isBefore(deadline) && !_stale(gen)) {
      await Future<void>.delayed(const Duration(seconds: 5));
      if (_stale(gen)) return null;
      // The probe draws from the same grace budget (Phase 5.7) instead
      // of stacking its own 25 s on top of it.
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return null;
      final exit = await _probeExit(gen, budget: left);
      final cc = exit?.country ?? '';
      if (matchesExitFilter(cc, st)) return exit;
      _rememberRejected(cc);
      _log('core is relocating the exit (saw ${cc.isEmpty ? '?' : cc})');
    }
    return null;
  }

  /// Top-level so it is unit-testable without a controller (or a tunnel).
  ///
  /// An exit whose country could not be determined is *accepted*: a broken geo
  /// lookup must not turn into an endless re-dial loop.
  ///
  /// The rule judged is the *effective* one (see
  /// VpnSettings.effectiveExitFilter): a picked Tor exit country overrides
  /// the stored filter while Tor is in the path. With [torExitStrict] on,
  /// only that exact country counts — anything else (except an unknown
  /// country, per the loop protection above) is rejected, so the search
  /// keeps re-dialling until Tor lands there.
  static bool matchesExitFilter(String? exitCountry, VpnSettings st) {
    final f = st.effectiveExitFilter;
    if (f == ExitFilter.off || st.exitRulePaused) return true;
    final c = SocksProbe.countryCode(exitCountry ?? '');
    if (c.isEmpty) return true;
    if (st.torExitEnforced && st.torExitStrict) {
      return c == st.torExitCountry;
    }
    bool blocked() =>
        st.effectiveExitBlocked.map((e) => e.toUpperCase()).contains(c);
    if (f == ExitFilter.nonIran) return !blocked();
    // Preferred: the wanted countries are accepted explicitly, everything else
    // still has to clear the blocked list (so clearing the preferred list can
    // never let Iran back in).
    final want = st.effectiveExitPreferred.map((e) => e.toUpperCase());
    if (want.contains(c)) return true;
    return !blocked();
  }

  /// First dial of a search: the verified pin from the last accepted tunnel,
  /// so a gateway that reached a good exit once is tried again before any
  /// scanning. A pin never shortens validation — the attempt runs the same
  /// exit probe as a fresh scan, and a bad pin is invalidated on the spot.
  Future<Dial?> _pinnedDial() async {
    if (!exitRuleEnforced) return null;
    if (settings.endpoint.trim().isNotEmpty) return null; // manual pin wins
    final pin = await loadExitPin(await currentNetworkKind());
    if (pin == null) return null;
    _log('exit pin: reusing ${pin.protocol} gateway that gave ${pin.country}');
    return (endpoint: pin.endpoint, protocol: pin.protocol);
  }

  /// After a tunnel is accepted with a dialable peer address, remember it so
  /// the next search starts there (see [ExitPin]).
  Future<void> _savePin(Dial dial, String country) async {
    if (dial.endpoint.isEmpty || !usablePeer(dial.endpoint)) return;
    await storeExitPin(ExitPin(
      endpoint: dial.endpoint,
      protocol: dial.protocol,
      country: country,
      network: await currentNetworkKind(),
      savedAtMs: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  /// Brings the tunnel up and — while [ExitFilter] is on — keeps re-dialling
  /// until the exit IP belongs to a country the user accepts.
  Future<void> connect() => _claimConnect(_connect);

  Future<void> _connect(int gen) async {
    if (Platform.isIOS) IosPolicy.normalize(settings);
    // Never open a tunnel on a build that has been retired. The
    // latch/busy were claimed synchronously by _claimConnect, so a
    // second tap during this gate cannot start a rival attempt.
    if (await _releaseGate()) return;
    // Cancelled/disconnected while the gate ran: do not resurrect
    // _wantUp behind the teardown's back.
    if (gen != _generation) return;
    _wantUp = true;
    _userDisconnect = false;
    // Aether 2.5.0 hard-fails on a wrong --bind; CoreLaunch sanitises
    // before launch, and the user is told their port was replaced.
    if (CoreLaunch.invalidBinds(settings).isNotEmpty) {
      _log(s.errBindInvalid);
      toast = s.errBindInvalid;
    }
    _clearExitPrompt();
    if (!_watchdogResume) {
      _exitSearchSince = null;
    }
    _fallback = null;
    _setGen(gen, snapshot.copyWith(
      phase: EnginePhase.preparing,
      message: s.preparing,
      clearExit: true,
    ));
    try {
      if (settings.mode == ConnectionMode.vpn &&
          (Platform.isAndroid || Platform.isIOS)) {
        final ok = await engine.prepareVpn();
        if (!ok) {
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.error,
            message: s.needVpnPerm,
          ));
          return;
        }
      }
      if (settings.mode == ConnectionMode.vpn && Platform.isWindows) {
        await _refreshWindowsFacts();
        if (!elevated) _log('$needAdminText ($windowsLabel)');
      }
      final dial = _pendingDial;
      _pendingDial = null;
      if (!exitRuleEnforced) {
        await _runAttempt(gen, endpoint: dial?.endpoint);
        return;
      }
      // A watchdog-triggered reconnect resumes the same exit search instead of
      // restarting it, otherwise the retry loop resets the counter forever and
      // `exitMaxTries` can never be reached (infinite re-dial churn).
      final isWatchdogResume = _watchdogResume && _exitSearchSince != null;
      if (!isWatchdogResume) {
        _exitTries = 0;
        _rejectedExits.clear();
        _exitSearchSince = DateTime.now();
      }
      _log('exit filter: $exitFilterLabel');
      _armPromptTimer();
      var next = dial ?? await _pinnedDial();
      // How many times the whole ladder has been walked. Every pass after the
      // first hands the escalation a different rung, which is what makes the
      // MASQUE carrier (and with it the gateway pool) alternate.
      var epoch = 0;
      while (!_stale(gen)) {
        // A decision taken while this loop was dialling ("connect with the Iran
        // IP", a rule changed on the Config page) lands in _pendingDial and is
        // picked up here, so the very next pass honours it.
        final requested = _pendingDial;
        if (requested != null) {
          _pendingDial = null;
          next = requested;
        }
        // Hoisted into fresh finals: a closure sees the *declared* type of a
        // captured local, never its promoted one, so the protocol name has to
        // be unwrapped before firstWhere is built.
        final hop = next;
        final hopProtocol = hop?.protocol;
        final outcome = await _runAttempt(
          gen,
          endpoint: hop?.endpoint,
          epoch: epoch,
          only: hopProtocol == null
              ? null
              : Protocol.values.firstWhere((p) => p.name == hopProtocol,
                  orElse: () => settings.protocol),
        );
        epoch++;
        next = null;
        if (outcome == AttemptOutcome.accepted || _stale(gen)) return;
        if (!exitRuleEnforced) {
          // The rule was switched off mid-search (usually by choosing "connect
          // with the Iran IP"): keep going, but now every exit is acceptable.
          if (outcome == AttemptOutcome.rejected) {
            final last = _lastExit;
            final Dial? fb = _pendingDial ??
                _fallback ??
                (last == null
                    ? null
                    : (endpoint: last.endpoint, protocol: last.protocol));
            _pendingDial = null;
            next = fb;
          }
          continue;
        }
        if (outcome == AttemptOutcome.rejected) _exitTries++;
        if (outcome == AttemptOutcome.rejected &&
            _exitTries >= settings.exitMaxTries) {
          _promptTimer?.cancel();
          _log('exit filter: $_exitTries tunnels rejected');
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.error,
            message: s.exitNotFound(exitFilterLabel),
            clearConnectedAt: true,
            clearExit: true,
          ));
          _scheduleWatchdog();
          return;
        }
        if (outcome == AttemptOutcome.failed) {
          // Nothing came up at all: that is a network problem, not an exit
          // problem. _runAttempt already reported it and armed the watchdog,
          // so retrying here would only churn.
          _pendingDial = null;
          return;
        }
        if (!_userDisconnect) _armPromptTimer();
      }
    } finally {
      // busy/latch release lives in _claimConnect.
      notifyListeners();
    }
  }

  /// One pass over the protocol ladder:
  ///   [AttemptOutcome.accepted] — a tunnel is up and its exit is acceptable,
  ///   [AttemptOutcome.rejected] — tunnels came up but only in countries the
  ///       user does not want, so the search should continue,
  ///   [AttemptOutcome.failed]   — no tunnel at all (this is a network error,
  ///       not an exit-country problem).
  Future<AttemptOutcome> _runAttempt(
    int gen, {
    String? endpoint,
    Protocol? only,
    int epoch = 0,
  }) async {
    final ladder =
        only != null ? <Protocol>[only] : CoreLaunch.smartLadder(settings);
    var lastError = 'connect failed';
    for (var i = 0; i < ladder.length; i++) {
      if (_stale(gen)) return AttemptOutcome.failed;
      final proto = ladder[i];
      // Smart Connect escalates here: the second rung takes the TCP carrier with
      // a fragmented ClientHello and ECH, and later passes alternate the carrier
      // (see [CoreLaunch.smartVariant]). The index is global across passes, so a
      // repeated search does not replay the same rung forever.
      final attempt = _variant(epoch * ladder.length + i, ladder, proto,
          endpoint: endpoint);
      // The protocol that actually runs: identical to the rung, except a
      // reverse hop rewrites WireGuard to MASQUE (see CoreLaunch.smartVariant).
      // Everything downstream — display, wait, pin — must name the protocol
      // that ran, or a saved pin would later re-dial the refused one.
      final dialProto = attempt.protocol;
      _setGen(gen, snapshot.copyWith(
        phase: EnginePhase.scanning,
        protocol: dialProto.name,
        message: _rejectedExits.isEmpty
            ? '${s.protocol}: ${dialProto.name}'
            : exitSearchStatus,
      ));
      try {
        // The variant carries the effective protocol: a reverse hop rewrites
        // a WireGuard rung to MASQUE (see CoreLaunch.smartVariant), so the
        // override must come from the variant, not the raw ladder rung —
        // passing the rung would send AETHER_PROTOCOL=wg to a core that
        // refuses WireGuard through a reverse hop.
        await engine.start(attempt, protocol: dialProto);
      } catch (e) {
        lastError = '$e';
        _log('start ${dialProto.name}: $e');
        // The very first rung of a pass is the pinned gateway when one exists;
        // if it cannot even start, the pin is dead — drop it so the remaining
        // rungs scan fresh instead of retrying the stale peer every pass.
        if (i == 0 && epoch == 0 && endpoint != null && endpoint.isNotEmpty) {
          unawaited(invalidateExitPin());
        }
        await engine.stop();
        continue;
      }
      var up = await _waitConnected(dialProto, gen);
      if (up && Platform.isIOS && !_stale(gen)) {
        try {
          // Native readiness proves SOCKS; also prove the actual device route.
          await SocksProbe.proveDevice();
        } catch (e) {
          up = false;
          _setGen(gen, snapshot.copyWith(
              phase: EnginePhase.error,
              message: friendlyCoreError('$e', s)));
        }
      }
      if (_stale(gen)) return AttemptOutcome.failed;
      if (up) {
        // Engine says connected (native already proved the data plane):
        // start the dashboard now, not after exit acceptance.
        _beginDashboard(gen);
        final exit = await _probeExit(gen);
        if (exit == null && CoreLaunch.isChainHop(settings)) {
          // The HTTPS geo lookup through the hop never answered. That alone
          // must not kill a tunnel whose traffic demonstrably flows: the
          // native side proved plain HTTP through this same hop listener
          // before publishing "connected", and prove() re-checks it here.
          // Accept with an unknown exit (matchesExitFilter's loop
          // protection); the dashboard keeps retrying the exit lookup.
          // Only when traffic itself cannot be proven is this the dead-hop
          // case: fail with the hop named instead of silently falling back
          // to the WARP exit.
          if (await _hopTrafficProven()) {
            _log('chain hop exit lookup failed but traffic proven; '
                'accepting unknown exit');
          } else {
          _log('chain hop did not serve an exit');
          _stopDashboard();
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.error,
            message: s.hopNotReady(
              CoreLaunch.isPsiphon(settings) ? 'Psiphon' : 'Tor',
            ),
            clearConnectedAt: true,
            clearExit: true,
          ));
          await engine.stop();
          _scheduleWatchdog();
          return AttemptOutcome.failed;
          }
        }
        final cc = exit?.country ?? '';
        // Only a real peer address is worth remembering: the colo code from a
        // trace (`FRA`, `IAD`) is not something the core can dial.
        final ep = usablePeer(snapshot.endpoint)
            ? snapshot.endpoint
            : (usablePeer(exit?.colo) ? exit!.colo : '');
        _lastExit = (
          ip: exit?.ip ?? '',
          country: cc,
          endpoint: ep,
          protocol: dialProto.name,
        );
        if (matchesExitFilter(cc, settings)) {
          unawaited(_finalizeConnected(dialProto, gen));
          unawaited(_savePin(
            (endpoint: ep, protocol: dialProto.name),
            cc,
          ));
          return AttemptOutcome.accepted;
        }
        _rememberRejected(cc);
        // This gateway just produced a blocked exit: if it came from the pin,
        // the pin is stale — drop it so the next pass scans fresh.
        unawaited(invalidateExitPin());
        _log('exit ${cc.isEmpty ? '?' : cc} rejected — looking for '
            '$exitFilterLabel');
        // Remember a working tunnel that only has the wrong country: it is the
        // one-tap fallback offered when the search runs long.
        if (cc.isNotEmpty &&
            settings.exitBlocked.map((e) => e.toUpperCase()).contains(cc)) {
          _fallback = (endpoint: ep, protocol: dialProto.name);
        }
        // The core was handed the same rule and re-dials the gateway on its
        // own when the exit sits in a blocked country; tearing the tunnel down
        // at the first wrong answer fights that mechanism and is what makes a
        // filtered connect slow. Give it one grace window first.
        final moved = await _awaitCoreRelocation(attempt, gen);
        if (moved != null) {
          _lastExit = (
            ip: moved.ip,
            country: moved.country,
            endpoint: ep,
            protocol: dialProto.name,
          );
          unawaited(_finalizeConnected(dialProto, gen));
          unawaited(_savePin(
            (endpoint: ep, protocol: dialProto.name),
            moved.country,
          ));
          return AttemptOutcome.accepted;
        }
        _stopDashboard();
        await engine.stop();
        _setGen(gen, snapshot.copyWith(
          phase: EnginePhase.scanning,
          message: exitSearchStatus,
          clearConnectedAt: true,
          clearExit: true,
        ));
        continue;
      }
      lastError = snapshot.phase == EnginePhase.error &&
              snapshot.message.isNotEmpty
          ? snapshot.message
          : (Platform.isWindows && WindowsEngine.instance.lastError.isNotEmpty
              ? WindowsEngine.instance.lastError
              : 'timeout');
      _log('${dialProto.name}: $lastError');
      await engine.stop();
    }
    if (_stale(gen)) return AttemptOutcome.failed;
    if (_rejectedExits.isNotEmpty && exitRuleEnforced) {
      // Tunnels came up, just not where the user wants to land: keep the
      // search honest instead of reporting a dead network. (Once the filter
      // has been switched off mid-search this branch is skipped, so a real
      // failure is still reported as a failure.)
      _setGen(gen, snapshot.copyWith(
        phase: EnginePhase.scanning,
        message: exitSearchStatus,
        clearConnectedAt: true,
        clearExit: true,
      ));
      return AttemptOutcome.rejected;
    }
    _promptTimer?.cancel();
    _setGen(gen, snapshot.copyWith(
      phase: EnginePhase.error,
      message: friendlyCoreError(lastError, s),
      clearConnectedAt: true,
    ));
    _scheduleWatchdog();
    return AttemptOutcome.failed;
  }

  /// The tunnel is up *and* its exit is acceptable: publish the connected state.
  Future<void> _finalizeConnected(Protocol proto, int gen) async {
    _watchdogTries = 0;
    _lastHealthy = DateTime.now();
    _promptTimer?.cancel();
    exitPrompt = false;
    _fallback = null;
    _exitSearchSince = null;
    _setGen(gen, snapshot.copyWith(
      phase: EnginePhase.connected,
      protocol: snapshot.protocol.isEmpty ? proto.name : snapshot.protocol,
      message: snapshot.message.isEmpty ? s.active : snapshot.message,
      connectedAt: snapshot.connectedAt ?? DateTime.now(),
    ));
    _beginDashboard(gen);
    _log('exit accepted: ${snapshot.country.isEmpty ? '?' : snapshot.country} '
        '${snapshot.ip}');
    // One-time scan-mode step-down: ship with turbo, settle on balanced after
    // the first successful scan+connect (user request).
    if (settings.scan == ScanMode.turbo) {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool('scanTurboReverted') ?? false)) {
        settings.scan = ScanMode.balanced;
        await persist();
        await prefs.setBool('scanTurboReverted', true);
      }
    }
  }

  /// Starts (once per generation) the stats poller and uptime clock and
  /// stamps [EngineSnapshot.connectedAt] if the engine-connected moment has
  /// not been stamped yet. Called when the engine reports connected and
  /// again at acceptance; the second call is a no-op so the rate meter is
  /// never reset under a running tunnel.
  void _beginDashboard(int gen) {
    if (_dashboardGen == gen) return;
    _dashboardGen = gen;
    _lastHealthy = DateTime.now();
    if (snapshot.connectedAt == null) {
      _setGen(gen, snapshot.copyWith(connectedAt: DateTime.now()));
    }
    rate.reset();
    _startStats();
    _startUptimeClock();
  }

  void _stopDashboard() {
    _dashboardGen = -1;
    _statsTimer?.cancel();
    _clock?.cancel();
  }

  /// Pure decision for tests: a chain hop with no geo answer is acceptable
  /// only when traffic through the hop itself is proven.
  static bool chainExitAcceptable({
    required bool exitKnown,
    required bool trafficProven,
  }) =>
      exitKnown || trafficProven;

  Future<bool> _hopTrafficProven() async {
    try {
      await SocksProbe.prove(
        port: devicePort,
        attempts: 1,
        timeout: const Duration(seconds: 8),
      );
      return chainExitAcceptable(exitKnown: false, trafficProven: true);
    } catch (_) {
      return chainExitAcceptable(exitKnown: false, trafficProven: false);
    }
  }

  /// Fresh exit lookup straight through the device-traffic SOCKS listener.
  /// The dashboard poller may already be running (it starts when the engine
  /// connects), but its exit refresh is periodic; without this fresh probe
  /// the filter could judge the *previous* tunnel's country.
  ///
  /// The listener is the device port ([devicePort]): the hop's in chain mode,
  /// so the filter judges the hop's exit — the exit the user actually gets —
  /// instead of the WARP exit behind it.
  ///
  /// Stale-display rule: the probe's country is published as-is, even when
  /// it is empty — an unknown country must never keep showing the previous
  /// tunnel's flag. The IP keeps its old value when the probe has none (the
  /// IP is the liveness proof; a single failed lookup must not blank the
  /// card). When no probe answers at all in 25 s, the whole exit is cleared
  /// so the hero shows "detecting" instead of the previous tunnel's exit.
  Future<({String ip, String country, String colo, int pingMs})?>
      _probeExit(int gen,
          {Duration budget = const Duration(seconds: 25)}) async {
    ({String ip, String country, String colo, int pingMs})? last;
    final deadline = DateTime.now().add(budget);
    while (DateTime.now().isBefore(deadline) && !_stale(gen)) {
      try {
        // Each attempt gets only the time left of the total budget
        // (Phase 5.7): exitInfo's own stages used to overshoot the
        // deadline by up to ~22 s.
        final left = deadline.difference(DateTime.now());
        if (left <= Duration.zero) break;
        final exit =
            await SocksProbe.exitInfo(
              port: devicePort,
              // Cap each attempt: one slow HTTPS geo lookup through a hop
              // used to eat the whole 25 s budget, so no retry ever ran.
              timeout: left < const Duration(seconds: 8)
                  ? left
                  : const Duration(seconds: 8),
            );
        final cc = SocksProbe.countryCode(exit.country);
        last = (
          ip: exit.ip,
          country: cc,
          colo: exit.colo,
          pingMs: exit.pingMs,
        );
        if (cc.isNotEmpty) break;
      } catch (e) {
        AppLog.report('controller.probeExit', e);
      }
      final wait = deadline.difference(DateTime.now());
      if (wait <= Duration.zero) break;
      await Future<void>.delayed(wait < const Duration(milliseconds: 900)
          ? wait
          : const Duration(milliseconds: 900));
    }
    if (last == null) {
      _setGen(gen, snapshot.copyWith(clearExit: true));
      return null;
    }
    _setGen(gen, snapshot.copyWith(
      ip: last.ip.isEmpty ? snapshot.ip : last.ip,
      country: last.country,
      location: last.colo.isEmpty ? snapshot.location : last.colo,
      pingMs: last.pingMs,
    ));
    // A real round trip through a real tunnel, filed under the country that
    // tunnel actually exited in — the country picker's only ping source.
    unawaited(countryPings.record(last.country, last.pingMs));
    return last;
  }

  void _rememberRejected(String cc) {
    final key = cc.isEmpty ? '??' : cc.toUpperCase();
    _rejectedExits[key] = (_rejectedExits[key] ?? 0) + 1;
    notifyListeners();
  }

  /// Ladder entry [i] as settings the core can be started with — the protocol
  /// plus whatever Smart Connect escalation that pass calls for
  /// ([CoreLaunch.smartVariant] keeps the rules in one testable place).
  VpnSettings _variant(int i, List<Protocol> ladder, Protocol proto,
          {String? endpoint}) =>
      CoreLaunch.smartVariant(settings,
          index: i, ladder: ladder, proto: proto, endpoint: endpoint);

  // ── the "still looking?" question ────────────────────────────────────────

  void _armPromptTimer() {
    _promptTimer?.cancel();
    if (!exitRuleEnforced) return;
    _exitSearchSince ??= DateTime.now();
    final wait = settings.exitAskAfter <= 0 ? 180 : settings.exitAskAfter;
    _promptTimer = Timer(Duration(seconds: wait), _maybeAsk);
  }

  /// Fires only while the search really is still running: a tunnel that came
  /// up on an accepted exit, or a user who gave up, must never be interrupted
  /// by a stale question.
  void _maybeAsk() {
    if (!_wantUp || _userDisconnect || exitPrompt) return;
    if (!exitRuleEnforced) return;
    if (snapshot.phase == EnginePhase.connected) return;
    final since = _exitSearchSince;
    if (since == null) return;
    if (DateTime.now().difference(since).inSeconds < settings.exitAskAfter) {
      _armPromptTimer();
      return;
    }
    _promptAsks++;
    // Only ever *set* the one-tap fallback here; a tunnel that came up in a
    // country other than the blocked one is not a fallback worth offering.
    final last = _lastExit;
    final cc = last?.country ?? '';
    if (last != null &&
        cc.isNotEmpty &&
        settings.exitBlocked.map((e) => e.toUpperCase()).contains(cc)) {
      _fallback = (endpoint: last.endpoint, protocol: last.protocol);
    }
    exitPromptBody = s.exitPromptBody(
      _promptAsks *
          (settings.exitAskAfter <= 0 ? 180 : settings.exitAskAfter) ~/
          60,
      exitFilterLabel,
      _exitTries,
    );
    exitPrompt = true;
    _log('exit search: ${settings.exitAskAfter}s elapsed — asking the user');
    notifyListeners();
  }

  void _clearExitPrompt() {
    exitPrompt = false;
    exitPromptBody = '';
    _promptTimer?.cancel();
  }

  /// "Keep scanning": the search continues and the question comes back after
  /// another [VpnSettings.exitAskAfter]. When the search had already given up
  /// (max tries reached), it is restarted from scratch.
  /// The way back from the one-tap answer: the rule was never lost, so this
  /// just stops pausing it and re-dials until an exit matches again.
  ///
  /// Aether-only by design (like [keepSearchingForExit] and
  /// [acceptBlockedExit] below): the exit-country search exists only for
  /// Aether — Xray exits are Cloudflare's, not a scanned gateway — so these
  /// helpers intentionally dial [connect] directly, never [reconnect].
  Future<void> resumeExitRule() async {
    if (!settings.exitRulePaused) return;
    settings.exitRulePaused = false;
    // acceptBlockedExit() disabled quick reconnect because it would have kept
    // the last *foreign* gateway; with the rule back on that no longer
    // applies, so restore the user's preference.
    settings.quickReconnect = true;
    await persist();
    notifyListeners();
    _log('exit rule back on: $exitFilterLabel');
    if (snapshot.isActive || busy) {
      await disconnect();
    }
    await connect(); // Aether-only by design: see the doc comment above.
  }

  Future<void> keepSearchingForExit() async {
    // Restart when nothing is actually searching any more — after
    // max-tries exhaustion _wantUp stays true for the watchdog, so
    // the old !busy && !_wantUp test made this button dead (Phase 4).
    final restart = exitSearchNeedsRestart(
      busy: busy,
      wantUp: _wantUp,
      phase: snapshot.phase,
    );
    _clearExitPrompt();
    _exitSearchSince = DateTime.now();
    _log('exit search: continuing');
    if (restart) {
      _exitTries = 0;
      _rejectedExits.clear();
      await connect(); // Aether-only by design: see resumeExitRule.
      return;
    }
    _armPromptTimer();
    notifyListeners();
  }

  /// "Connect with the Iran IP": the rule is **paused**, not deleted. When a
  /// search is still in flight the running attempt is left alone — stopping it
  /// mid-dial would fight the engine — and the next pass dials the gateway that
  /// already produced that exit. With nothing running, a connection is started
  /// straight away on that same gateway.
  ///
  /// Pausing instead of switching the rule off is what keeps "only the local IP
  /// connects" from becoming permanent: the very next press of [resumeExitRule]
  /// puts the user's countries back, and so does a new search after the pause.
  Future<void> acceptBlockedExit() async {
    final fb = _fallback;
    // Only a genuinely in-flight search picks _pendingDial up.
    // _wantUp alone stays true after max-tries exhaustion, when no
    // loop is running — trusting it made this button dead too.
    final wasSearching = busy;
    _clearExitPrompt();
    _exitTries = 0;
    _rejectedExits.clear();
    _exitSearchSince = null;
    settings.exitRulePaused = true;
    // Quick reconnect would hand the core the last *foreign* gateway it liked;
    // the user just asked for the Iranian exit instead.
    settings.quickReconnect = false;
    _pendingDial = fb;
    await persist();
    _log(fb == null
        ? 'exit rule paused — connecting with whatever exit comes up'
        : 'exit rule paused — redialling ${fb.endpoint.isEmpty ? 'the last gateway' : fb.endpoint}');
    if (wasSearching) return; // the in-flight loop picks _pendingDial up
    if (snapshot.phase == EnginePhase.connected) return; // already up
    // _pendingDial stays set: connect() consumes it as the first dial.
    _wantUp = true;
    _userDisconnect = false;
    await connect(); // Aether-only by design: see resumeExitRule.
  }

  /// Brings an Xray tunnel up: build the config (secrets from secure
  /// storage, never from code), hand it to the native Xray core, wait for
  /// the core to report running, then prove the SOCKS data plane before
  /// calling it connected. The exit-country search does not apply here:
  /// Worker/WARP exits are Cloudflare's, not a scanned gateway.
  Future<void> connectXray() => _claimConnect(_connectXray);

  /// Failure cleanup for the Xray path: stop the core AND the
  /// Windows TUN/proxy capture in front of it. The generic catch
  /// used to stop only the core, orphaning capture pointing at a
  /// dead listener (Phase 4). keepBlock preserves the kill-switch
  /// block exactly like the recovery teardown at connect start.
  Future<void> _stopCaptureAfterXrayFailure(int gen) async {
    // A superseded attempt must not clean up: the teardown that
    // replaced it owns the full stop, and this keepBlock stop
    // queueing after it would re-engage the block/proxy the user
    // just disconnected from.
    if (gen != _generation) return;
    try {
      await xray.stop();
    } catch (e) {
      _log('xray stop after failure: $e');
    }
    try {
      await engine.stop(keepBlock: settings.killSwitch);
    } catch (e) {
      _log('capture stop after xray failure: $e');
    }
  }

  Future<void> _connectXray(int gen) async {
    XrayEngine.requireSupported();
    if (await _releaseGate()) return;
    if (gen != _generation) return; // cancelled during the gate
    _wantUp = true;
    _userDisconnect = false;
    _setGen(gen, snapshot.copyWith(
      phase: EnginePhase.preparing,
      message: s.preparing,
      clearExit: true,
    ));
    try {
      // One tunnel at a time: Aether must be down before Xray starts.
      // On Windows this is a recovery teardown when the watchdog
      // re-dials: keep the kill-switch block until Xray capture proves.
      await engine.stop(keepBlock: settings.killSwitch);
      final uuid = await SecureStore.readWorkerUuid();
      WarpAccount? warp;
      final warpJson = await SecureStore.readWarpAccount();
      if (warpJson != null && warpJson.isNotEmpty) {
        try {
          warp = WarpAccount.fromJson(
            jsonDecode(warpJson) as Map<String, dynamic>,
          );
        } catch (_) {
          warp = null;
        }
      }
      final config = XrayConfigBuilder.buildJson(
        settings,
        workerUuid: uuid,
        warpAccount: warp,
      );
      if (settings.mode == ConnectionMode.vpn &&
          (Platform.isAndroid || Platform.isIOS)) {
        final ok = await engine.prepareVpn();
        if (!ok) {
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.error,
            message: s.needVpnPerm,
          ));
          return;
        }
      }
      // The native side's lastError can be stale from a previous
      // attempt; only a *new* error fails the wait fast.
      final initialError = '${(await xray.status())['error'] ?? ''}';
      await xray.start(
        config,
        vpnMode: settings.mode == ConnectionMode.vpn,
        killSwitch: settings.killSwitch,
      );
      // Wait for the native core to report running (generous budget: the
      // first WARP handshake on a filtered network is the slow part).
      // A core that already died fails fast instead of burning the
      // whole 120 s (Phase 4).
      final deadline = DateTime.now().add(const Duration(seconds: 120));
      var up = false;
      var coreFailed = false;
      while (DateTime.now().isBefore(deadline) && !_stale(gen)) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final st = await xray.status();
        final decision =
            XrayEngine.waitDecision(st, initialError: initialError);
        if (decision == XrayWaitDecision.running) {
          up = true;
          break;
        }
        if (decision == XrayWaitDecision.failed) {
          coreFailed = true;
          final why = '${st['error'] ?? ''}'.trim();
          if (why.isNotEmpty) _log('xray core failed: $why');
          break;
        }
      }
      if (!up || _stale(gen)) {
        await _stopCaptureAfterXrayFailure(gen);
        _setGen(gen, snapshot.copyWith(
          phase: EnginePhase.error,
          message: up
              ? s.disconnecting
              : coreFailed
                  ? s.xrayNoTraffic
                  : s.xrayTimedOut,
        ));
        return;
      }
      // Prove the data plane through the same SOCKS listener the dashboard
      // uses — a listener that carries nothing is not a connection.
      try {
        await SocksProbe.prove(port: settings.socksPort);
      } catch (e) {
        // The raw error is in the log; the UI gets the localised sentence.
        _log('xray prove failed: $e');
        await xray.stop();
        _setGen(gen, snapshot.copyWith(
          phase: EnginePhase.error,
          message: s.xrayNoTraffic,
        ));
        return;
      }
      if (Platform.isWindows) {
        // xray.exe only serves SOCKS; the device capture in front of it
        // (WinTUN + egress gate, or the verified system proxy) is the
        // engine's job — the same capture the Aether path uses. Without
        // it, "connected" would mean a SOCKS listener nobody uses.
        await engine.startCaptureOnly(settings);
        final st = await engine.status();
        if (st['phase'] != EnginePhase.connected.name) {
          await _stopCaptureAfterXrayFailure(gen);
          final why = '${st['message'] ?? ''}';
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.error,
            message: why.isNotEmpty ? why : s.xrayNoTraffic,
          ));
          return;
        }
      }
      _watchdogTries = 0;
      _lastHealthy = DateTime.now();
      _setGen(gen, snapshot.copyWith(
        phase: EnginePhase.connected,
        protocol: 'xray-${settings.xrayMode.name}',
        message: s.active,
        connectedAt: DateTime.now(),
      ));
      _beginDashboard(gen);
      _log('xray connected: ${settings.xrayMode.name}');
    } on StateError catch (e) {
      // Missing Worker / WARP account / bad config: an honest error, not a
      // spinner. The wizard is where it gets fixed.
      _log('xray: $e');
      await _stopCaptureAfterXrayFailure(gen);
      _setGen(gen, snapshot.copyWith(
        phase: EnginePhase.error,
        message: e.message,
      ));
    } catch (e) {
      _log('xray: $e');
      await _stopCaptureAfterXrayFailure(gen);
      _setGen(gen, snapshot.copyWith(
        phase: EnginePhase.error,
        message: '$e',
      ));
    } finally {
      // busy/latch release lives in _claimConnect.
      notifyListeners();
    }
  }

  /// Tears an Xray tunnel down.
  Future<void> disconnectXray() => _claimTeardown(_disconnectXray);

  Future<void> _disconnectXray() async {
    unawaited(countryPings.flush());
    _wantUp = false;
    _userDisconnect = true;
    _watchdogTimer?.cancel();
    _stopDashboard();
    rate.reset();
    _set(snapshot.copyWith(
        phase: EnginePhase.disconnecting, message: s.disconnecting));
    try {
      await xray.stop();
      // Windows: the WinTUN/proxy capture in front of xray.exe is the
      // engine's — tear it down too (user disconnect: full disengage).
      await engine.stop();
    } finally {
      _set(const EngineSnapshot());
    }
  }

  Future<void> disconnect() => _claimTeardown(_disconnect);

  Future<void> _disconnect() async {
    unawaited(countryPings.flush());
    _wantUp = false;
    _userDisconnect = true;
    _watchdogTries = 0;
    _watchdogTimer?.cancel();
    _clearExitPrompt();
    _exitSearchSince = null;
    _exitTries = 0;
    _rejectedExits.clear();
    _fallback = null;
    _pendingDial = null;
    lanEndpoint = lanUser = lanPass = null;
    _stopDashboard();
    rate.reset();
    _set(snapshot.copyWith(
        phase: EnginePhase.disconnecting, message: s.disconnecting));
    try {
      // The orb's disconnect path must also stop an Xray tunnel.
      if (xray.isRunning) await xray.stop();
      await engine.stop();
    } finally {
      _set(const EngineSnapshot());
    }
  }

  /// Waits for the engine (native Android service or Windows process runner)
  /// to publish `connected`. On Android that state already includes the
  /// native data-plane proof; on Windows the engine proves traffic itself
  /// before flipping the phase.
  Future<bool> _waitConnected(Protocol proto, int gen) async {
    // Generous budget: the gateway scan on a filtered network is the slow
    // part (the reference client gives MASQUE 60s, then races the h2 carrier). Cutting
    // at 60s while the core is still mid-scan is what produced the endless
    // spinner and ladder churn. A standalone Psiphon/Tor mode, a reverse
    // hop or a chain hop is slower still — Psiphon gets up to 180 s to come
    // up and Tor's bootstrap plus bridges usually take a minute or two — so
    // those get a 300 s budget instead of being cut off mid-bootstrap.
    final budget = CoreLaunch.isSlowHop(settings)
        ? const Duration(seconds: 300)
        : (Platform.isAndroid || Platform.isIOS)
            ? const Duration(seconds: 210)
            : const Duration(seconds: 150);
    final deadline = DateTime.now().add(budget);
    // In chain mode the engine's "connected" only means the tunnel is up;
    // the device path is the hop, and the hop can still be starting. The
    // core holds the hop's listener from the start, but the SOCKS handshake
    // only completes once the core starts relaying to a tunnelled hop
    // (Psiphon: its start() returns after the first tunnel; Tor: serve()
    // starts after bootstrap) — so a successful handshake IS the readiness
    // signal, and no log parsing is needed. Until it succeeds the loop
    // keeps waiting inside the same budget, and the spinner says the hop
    // is starting instead of claiming "connected" on a WARP exit.
    Future<bool> hopReady() async {
      if (!CoreLaunch.isChainHop(settings)) return true;
      final ok = await SocksProbe.handshake(
        port: settings.hopPort,
        timeout: const Duration(milliseconds: 600),
      );
      if (!ok) {
        _setGen(gen, snapshot.copyWith(
          phase: EnginePhase.connecting,
          message: s.hopWaiting(
            CoreLaunch.isPsiphon(settings) ? 'Psiphon' : 'Tor',
          ),
        ));
      }
      return ok;
    }

    while (DateTime.now().isBefore(deadline)) {
      if (_stale(gen)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // Native events already flow into _onEvent; polling keeps Windows and
      // missed broadcasts honest.
      if (snapshot.phase == EnginePhase.connected) {
        if (await hopReady()) return true;
      }
      if (snapshot.phase == EnginePhase.error) return false;
      try {
        final st = await engine.status();
        final phase = st['phase']?.toString() ?? '';
        if (phase == 'connected') {
          if (!await hopReady()) continue;
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.connected,
            endpoint: st['endpoint']?.toString() ?? snapshot.endpoint,
            protocol: st['protocol']?.toString() ?? proto.name,
            message: st['message']?.toString() ?? snapshot.message,
          ));
          return true;
        }
        if (phase == 'error') {
          final msg = st['message']?.toString() ?? '';
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.error,
            message: friendlyCoreError(
                msg.isEmpty ? snapshot.message : msg, s),
          ));
          return false;
        }
        // A transient 'disconnected' (restart teardown between attempts) is
        // not terminal: 'error' ends the attempt, '_wantUp' handles cancel.
        // Progress details for the spinner subtitle.
        final msg = st['message']?.toString() ?? '';
        if (msg.isNotEmpty && msg != snapshot.message) {
          _setGen(gen, snapshot.copyWith(message: msg));
        }
      } catch (e) {
        AppLog.report('controller.statusPoll', e);
      }
      if (Platform.isWindows) {
        final win = WindowsEngine.instance;
        if (win.phase == EnginePhase.connected) {
          if (!await hopReady()) continue;
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.connected,
            endpoint: win.endpoint,
            protocol: win.protocol,
            message: win.message,
          ));
          return true;
        }
        if (win.phase == EnginePhase.error) {
          _setGen(gen, snapshot.copyWith(
            phase: EnginePhase.error,
            message: friendlyCoreError(win.message, s),
          ));
          return false;
        }
      }
    }
    _log('connect attempt timed out after ${budget.inSeconds}s');
    return false;
  }

  /// Dashboard poller.
  ///
  /// Two different jobs, at two different costs. Every tick does one cheap
  /// plain-HTTP request through SOCKS: it is the liveness proof the watchdog
  /// judges and it refreshes the round-trip time. The full exit lookup (a DNS
  /// name plus a TLS/geo request) runs every [exitRefreshTicks] ticks instead of
  /// on every tick — it used to be a request through the tunnel every three
  /// seconds, which is traffic the user's own downloads then pay for.
  static const int exitRefreshTicks = 10;

  void _startStats() {
    _statsTimer?.cancel();
    var tick = 0;
    var inFlight = false;
    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      // Reentrancy guard: when the tunnel stalls, prove() can block for its
      // full 8 s timeout and unguarded ticks would pile up concurrently.
      if (inFlight || snapshot.phase != EnginePhase.connected) return;
      inFlight = true;
      tick++;
      // Counters first: they are a cheap local read, and the prove/exit
      // requests below can block for seconds through a hop — the meter
      // must not wait behind them (v1.10.1 frozen totals).
      await _readCounters();
      try {
        final ping = await SocksProbe.prove(
          port: devicePort,
          attempts: 1,
          timeout: const Duration(seconds: 8),
        );
        // While the exit is still unknown the card is skeleton, so
        // retry far more often than the steady-state cadence: a hop
        // that refused the first lookup (shared-egress 403/429) often
        // answers seconds later, and the user should not stare at a
        // blank card for a whole 20 s refresh period (v1.10.2 field
        // case: skeleton past 62 s).
        final refreshExit = tick % exitRefreshTicks == 1 ||
            (snapshot.ip.isEmpty && tick % 3 == 1);
        if (!refreshExit) {
          _set(snapshot.copyWith(pingMs: ping));
        } else {
          final exit = await SocksProbe.exitInfo(
              port: devicePort, timeout: const Duration(seconds: 8));
          if (exit.ip.isEmpty && exit.country.isEmpty) {
            // Transient lookup failure: keep the last exit. Three empty
            // refreshes in a row clear it (see _emptyExitProbes).
            _emptyExitProbes++;
            _set(snapshot.copyWith(pingMs: exit.pingMs));
            if (_emptyExitProbes >= 3) {
              _emptyExitProbes = 0;
              _set(snapshot.copyWith(clearExit: true));
            }
          } else {
            _emptyExitProbes = 0;
            _set(snapshot.copyWith(
              pingMs: exit.pingMs,
              ip: exit.ip.isEmpty ? snapshot.ip : exit.ip,
              // The country is published as-is (see _probeExit): an unknown
              // country must not keep showing the previous tunnel's flag.
              country: exit.country,
              location: exit.colo.isEmpty ? snapshot.location : exit.colo,
            ));
            // Same paired measurement as _probeExit, from the dashboard's
            // own refresh: keeps the picker's per-country ping current
            // while the tunnel runs.
            unawaited(countryPings.record(exit.country, exit.pingMs));
          }
        }
        _lastHealthy = DateTime.now();
      } catch (_) {
        final last = _lastHealthy;
        if (settings.watchdog &&
            last != null &&
            DateTime.now().difference(last).inSeconds >=
                settings.stallTimeout) {
          _log('watchdog: stall ${settings.stallTimeout}s');
          _set(snapshot.copyWith(
              phase: EnginePhase.error, message: s.watchdogStalled));
          _scheduleWatchdog(forceReconnect: true);
        }
      } finally {
        inFlight = false;
      }
    });
  }

  /// Pulls the byte counters out of the engine and feeds the rate meter.
  Future<void> _readCounters() async {
    try {
      final st = await engine.status();
      // Android publishes its counters through both the event stream and the
      // status poll; a platform that answers with neither keeps the last values
      // the events delivered, and the meter is fed either way.
      final down =
          int.tryParse('${st['download'] ?? ''}') ?? snapshot.downloadBytes;
      final up = int.tryParse('${st['upload'] ?? ''}') ?? snapshot.uploadBytes;
      final endpoint = '${st['endpoint'] ?? ''}';
      _set(snapshot.copyWith(
        downloadBytes: down,
        uploadBytes: up,
        endpoint: endpoint.isEmpty ? snapshot.endpoint : endpoint,
      ));
      // One counter domain per platform (Phase 5.3): on Windows the
      // core's --stats lines (see _log) are the meter's only source and
      // this poll — which reads the same counters back out of the
      // engine at a different cadence — must not feed it a second time.
      // Elsewhere the bridge/status counters are the only source.
      if (!Platform.isWindows) {
        rate.update(down, up, source: 'bridge-counters');
      }
    } catch (e) {
      // Status is best-effort: a single failed poll never stops the meter.
      AppLog.report('controller.readCounters', e);
    }
  }

  /// What the raw line shows, versus what the tunnel shows.
  ///
  /// The two addresses are the whole point: a user whose "exit IP" never
  /// changes (and always looks local) needs one answer to "is the VPN carrying
  /// my traffic at all?" before any theory about carriers or exits. The raw
  /// lookup deliberately bypasses every proxy, the tunnelled one goes through
  /// the core's SOCKS listener — the same path the apps use.
  String leakRawIp = '';
  String leakRawCountry = '';
  String leakTunnelIp = '';
  String leakTunnelCountry = '';
  String leakError = '';
  bool leakChecking = false;

  /// True when both lookups answered with the same public address, i.e. the
  /// traffic the phone sends is not going through the tunnel.
  bool get leakBypassed =>
      leakRawIp.isNotEmpty &&
      leakTunnelIp.isNotEmpty &&
      leakRawIp == leakTunnelIp;

  Future<void> runLeakCheck() async {
    if (leakChecking) return;
    leakChecking = true;
    leakError = '';
    notifyListeners();
    try {
      final raw = await SocksProbe.rawInfo();
      leakRawIp = raw.ip;
      leakRawCountry = raw.country;
      _log('raw line: ${raw.ip} (${raw.country.isEmpty ? '??' : raw.country})');
      if (snapshot.phase == EnginePhase.connected) {
        // The device-traffic listener (the hop in chain mode), not the
        // bare WARP port: the check exists to prove device traffic exits
        // where the UI says, and in chain mode those are different exits.
        final exit = await SocksProbe.exitInfo(port: devicePort);
        leakTunnelIp = exit.ip;
        leakTunnelCountry = exit.country;
        _log('through the tunnel: ${exit.ip} '
            '(${exit.country.isEmpty ? '??' : exit.country})');
      } else {
        leakTunnelIp = '';
        leakTunnelCountry = '';
      }
    } catch (e) {
      leakError = '$e';
      _log('leak check failed: $e');
    } finally {
      leakChecking = false;
      notifyListeners();
    }
  }

  /// Applies a new performance profile. It only takes effect on the next dial,
  /// so a running tunnel is offered the reconnect right away.
  Future<void> setPerf(PerfProfile profile) async {
    settings.perf = profile;
    settings.perfRxKb = 0;
    settings.perfTxKb = 0;
    await persist();
    _log('performance profile: ${profile.name}');
    notifyListeners();
  }

  /// True when the current split-tunnel choices are already in the running
  /// tunnel. Per-app rules are baked into the TUN device and the core's routing
  /// rules into its own process, so a change needs a re-dial — this is what the
  /// UI's "apply now" button checks.
  bool get splitNeedsRedial => snapshot.phase == EnginePhase.connected;

  /// Re-dials so the split rules (or the performance profile) take effect.
  /// Routes through [reconnect]: a Worker/WARP tunnel stays on Xray.
  Future<void> applyAndReconnect() async {
    if (!snapshot.isActive && !busy) return;
    _log('applying the new settings — reconnecting');
    await disconnect();
    await reconnect();
  }

  void _onEvent(Map<String, dynamic> event) {
    final type = event['type']?.toString();
    if (type == 'log') {
      _log('${event['line'] ?? event['message'] ?? ''}');
      return;
    }
    if (type == 'lan') {
      final raw = event['message']?.toString() ?? '';
      final parts = raw.split('|');
      if (parts.length >= 3) {
        lanEndpoint = parts[0];
        lanUser = parts[1];
        lanPass = parts[2];
        notifyListeners();
      }
      return;
    }
    if (type == 'status') {
      final phase = EnginePhase.values.firstWhere(
        (e) => e.name == event['phase'],
        orElse: () => snapshot.phase,
      );
      // A status event from an engine the user just stopped must not move
      // the orb (M6): after a cancel/disconnect only a 'disconnected' event
      // is still meaningful; a late 'connected'/'error' is stale.
      if (_userDisconnect && phase != EnginePhase.disconnected) return;
      // A queued 'disconnected' from the previous session must not
      // land on a fresh attempt already running (Windows status
      // events are delivered async; the attempt's own events follow).
      if (phase == EnginePhase.disconnected && busy && snapshot.isActive) {
        return;
      }
      final connectedAt = int.tryParse('${event['connectedAt'] ?? 0}') ?? 0;
      // A raw core error is English and names the core's own options; the
      // Connect page shows it as the status line, so translate the known
      // signatures into something actionable (unknown ones pass through).
      final rawMessage = event['message']?.toString() ?? snapshot.message;
      final shownMessage = phase == EnginePhase.error
          ? friendlyCoreError(rawMessage, s)
          : rawMessage;
      _set(snapshot.copyWith(
        phase: phase,
        connectedAt: Platform.isIOS && connectedAt > 0
            ? DateTime.fromMillisecondsSinceEpoch(connectedAt)
            : null,
        clearConnectedAt: Platform.isIOS && phase == EnginePhase.disconnected,
        clearExit: Platform.isIOS && phase == EnginePhase.disconnected,
        message: shownMessage,
        endpoint: event['endpoint']?.toString() ?? snapshot.endpoint,
        protocol: event['protocol']?.toString() ?? snapshot.protocol,
        downloadBytes: int.tryParse('${event['download'] ?? ''}') ??
            snapshot.downloadBytes,
        uploadBytes:
            int.tryParse('${event['upload'] ?? ''}') ?? snapshot.uploadBytes,
      ));
      if (Platform.isIOS && phase == EnginePhase.disconnected && !busy) {
        _wantUp = false;
        _statsTimer?.cancel();
        _clock?.cancel();
      }
      if (phase == EnginePhase.connected) {
        _watchdogTries = 0;
        _lastHealthy = DateTime.now();
      }
      if (phase == EnginePhase.error && !_userDisconnect) {
        _scheduleWatchdog();
      }
    }
  }

  /// Watchdog re-dial delay for attempt [tries] (1-based): exponential
  /// backoff — 2 s, 4 s, 8 s, 16 s, then capped at 32 s — so a line that
  /// just dropped gets a quick first retry, while a genuinely dead network
  /// is not hammered with a fresh scan every few seconds. Pure and
  /// unit-testable, like [useXrayFor].
  static Duration watchdogDelay(int tries) {
    if (tries <= 1) return const Duration(seconds: 2);
    final secs = 2 << (tries - 1); // 2, 4, 8, 16, 32, …
    return Duration(seconds: secs > 32 ? 32 : secs);
  }

  /// Most watchdog re-dials in a row before the app gives up and stays on
  /// the error state (a healthy connect resets the counter).
  static const int watchdogMaxTries = 5;

  void _scheduleWatchdog({bool forceReconnect = false}) {
    if (!_wantUp || !settings.watchdog || _watchdogTries >= watchdogMaxTries) {
      return;
    }
    _watchdogTries++;
    _watchdogTimer?.cancel();
    final delay = watchdogDelay(_watchdogTries);
    // A re-dial is now genuinely scheduled: say so on the orb instead of
    // leaving the error state up while the app is already recovering. The
    // error message stays — it is still the reason for the re-dial. Only an
    // error phase is relabelled; a phase that has moved on (a fresh manual
    // connect already scanning) is never stomped.
    if (snapshot.phase == EnginePhase.error) {
      _set(snapshot.copyWith(phase: EnginePhase.reconnecting));
    }
    _watchdogTimer = Timer(delay, () {
      if (_wantUp &&
          snapshot.phase != EnginePhase.connected &&
          snapshot.phase != EnginePhase.connecting &&
          snapshot.phase != EnginePhase.scanning &&
          snapshot.phase != EnginePhase.preparing) {
        unawaited((() async {
          _watchdogResume = true;
          try {
            // Routes through reconnect(): a stalled Xray tunnel is re-dialled
            // on Xray, never silently swapped to Aether.
            await reconnect();
          } finally {
            _watchdogResume = false;
          }
        })());
      }
    });
    if (forceReconnect) {
      _log('watchdog: reconnect scheduled in ${delay.inSeconds}s');
    }
  }

  /// Elevation and OS build never change for a running process, but they are
  /// only known after the first probe — and the UI shows them from the start.
  Future<void> _refreshWindowsFacts() async {
    if (!Platform.isWindows) return;
    final win = WindowsEngine.instance;
    elevated = await win.isAdmin();
    windowsLabel = (await win.windowsBuild()).label;
    notifyListeners();
  }

  /// Everything the Diagnostics page shows about the device VPN.
  Map<String, String> get tunInfo {
    if (!Platform.isWindows) return const {};
    return WindowsEngine.instance.tunInfo();
  }

  /// True when a device VPN was asked for but this instance cannot deliver it
  /// because it is not running as Administrator.
  bool get needsElevation =>
      Platform.isWindows && settings.mode == ConnectionMode.vpn && !elevated;

  String get needAdminText => s.needAdmin;

  /// One-tap UAC relaunch: closes this instance and reopens it elevated, so
  /// "restart as Administrator" is not a four-step manual dance.
  Future<void> restartAsAdmin() async {
    if (!Platform.isWindows) return;
    _log('restarting as Administrator…');
    final ok = await WindowsEngine.instance.restartElevated();
    if (!ok) {
      toast = s.elevationRefused;
      notifyListeners();
    }
  }

  void log(String line) => _log(line);

  /// Shows a message now. The pages use it for settings that only take effect
  /// on the next dial ("saved — reconnect to apply it"): the change is stored
  /// immediately, and pretending the running tunnel changed would be a lie.
  void notifyToast(String message) {
    toast = message;
    notifyListeners();
  }

  void _log(String line) {
    if (_disposed) return;
    // The core's own counters arrive as log lines on Windows (AETHER_STATS),
    // and they are the only byte source there.
    final counters = CoreStats.parse(line);
    if (counters != null && Platform.isWindows) {
      rate.update(counters.downBytes, counters.upBytes,
          source: 'core-stats');
      _set(snapshot.copyWith(
        downloadBytes: counters.downBytes,
        uploadBytes: counters.upBytes,
      ));
    }
    _logBuffer.add(line);
    logTick.value++;
  }

  void _set(EngineSnapshot next) {
    if (_disposed) return;
    snapshot = next;
    notifyListeners();
  }

  /// Generation-guarded [_set]: a snapshot write from an async attempt that
  /// has since been superseded (cancelled, re-dialled) is dropped silently.
  void _setGen(int gen, EngineSnapshot next) {
    if (_disposed || gen != _generation) return;
    snapshot = next;
    notifyListeners();
  }

  /// (Re)starts the 1-second uptime tick. Only [uptimeTick] listeners (the
  /// duration text on the Connect page) rebuild on each tick.
  void _startUptimeClock() {
    _clock?.cancel();
    _clock = Timer.periodic(
        const Duration(seconds: 1), (_) => uptimeTick.value++);
  }

  void clearLogs() {
    _logBuffer.clear();
    logTick.value++;
  }

  Future<void> recover() async {
    await engine.recoverNetwork();
    _log('network recovery requested');
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    uptimeTick.dispose();
    logTick.dispose();
    _events?.cancel();
    _winLogs?.cancel();
    _updateTimer?.cancel();
    _statsTimer?.cancel();
    _clock?.cancel();
    _watchdogTimer?.cancel();
    _promptTimer?.cancel();
    // Windows: if the app goes away while the tunnel is still up, stop the
    // engine too — kills the tunnel core, restores the routes and hands the
    // system proxy back the way we found it.
    if (Platform.isWindows && (snapshot.isActive || busy)) {
      unawaited(WindowsEngine.instance.stop());
    }
    super.dispose();
  }
}

/// What one pass over the protocol ladder produced — see [_runAttempt].
enum AttemptOutcome { accepted, rejected, failed }

/// True when [v] can be handed to the core as a peer address. A trace's colo
/// code (`FRA`, `IAD`) looks like a hostname but is not dialable, so it must
/// never end up in the custom-endpoint field.
bool usablePeer(String? v) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return false;
  if (RegExp(r'^[A-Za-z]{2,4}$').hasMatch(s)) return false;
  return s.contains('.') || s.contains(':');
}
