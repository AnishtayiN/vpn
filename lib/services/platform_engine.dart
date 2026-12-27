import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/engine_state.dart';
import '../models/settings.dart';
import 'app_log.dart';
import 'async_lock.dart';
import 'core_args.dart';
import 'elevated_handshake.dart';
import 'remote_config.dart';
import 'socks_probe.dart';
import 'split.dart';
import 'windows_killswitch.dart';
import 'windows_proxy.dart';
import 'windows_tun.dart';

class PlatformEngine {
  // Shared by the Android plugin and overlays/ios/Runner/VPNPlugin.swift.
  static const _channel = MethodChannel('nimbus.vpn/engine');
  static const _events = EventChannel('nimbus.vpn/events');

  Stream<Map<String, dynamic>> events() {
    // Windows has no native event channel: the engine publishes its
    // own status stream (Phase 4 — _emit used to be empty, so a dead
    // core showed "connected" until the next poll). The controller
    // already subscribes here at boot, so routing the stream is the
    // whole wiring.
    if (Platform.isWindows) return WindowsEngine.instance.statusEvents;
    return _events.receiveBroadcastStream().map((event) {
      if (event is Map) return Map<String, dynamic>.from(event);
      return jsonDecode('$event') as Map<String, dynamic>;
    });
  }

  Future<bool> prepareVpn() async {
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    final ok = await _channel.invokeMethod<bool>('prepareVpn');
    return ok ?? false;
  }

  Future<void> start(VpnSettings settings, {Protocol? protocol}) {
    final proto = protocol ?? settings.protocol;
    final cfg = {
      ...settings.toJson(),
      // The native side drives the core through environment variables only
      // (its documented contract); it knows its own config/temp paths.
      'env': CoreLaunch.environmentLines(
        settings,
        override: protocol,
        configPath: 'aether.toml',
      ),
      'protocol': (proto == Protocol.smart ? Protocol.masque : proto).name,
      'transport': settings.transport.name,
      'socksPort': settings.socksPort,
      // The SOCKS listener device traffic goes through: the hop's own
      // listener in chain mode, else the tunnel's. The native side routes
      // the TUN bridge (and the LAN share) at this port and validates
      // traffic through it; the core's own listener stays on socksPort.
      // iOS ignores this key — IosPolicy forces hops off there, so the
      // device port is always the SOCKS port and no Swift change is needed.
      'devicePort': settings.devicePort,
      'tunMtu': settings.deviceMtu,
      'killSwitch': settings.killSwitch,
      'bypassLan': settings.bypassLan,
    };
    if (Platform.isAndroid || Platform.isIOS) {
      return _channel.invokeMethod('start', cfg);
    }
    if (Platform.isWindows) {
      return WindowsEngine.instance.start(settings, protocol: protocol);
    }
    throw UnsupportedError('Unsupported platform');
  }

  /// [keepBlock] (Windows only): a recovery teardown that must keep the
  /// kill-switch block (and the dead-listener proxy) in place while the
  /// watchdog re-dials. User disconnects always pass false.
  Future<void> stop({bool keepBlock = false}) {
    if (Platform.isAndroid || Platform.isIOS) {
      return _channel.invokeMethod('stop');
    }
    if (Platform.isWindows) {
      return WindowsEngine.instance.stop(keepBlock: keepBlock);
    }
    return Future.value();
  }

  /// Windows: engage the kill-switch block now (used when the Xray core
  /// dies unexpectedly — the Aether core's own exit handler engages it
  /// inside the engine). No-op off Windows / when not armed.
  Future<void> engageKillSwitch() async {
    if (Platform.isWindows) return WindowsEngine.instance.engageKillSwitch();
  }

  Future<Map<String, dynamic>> status() async {
    if (Platform.isAndroid || Platform.isIOS) {
      final map = await _channel.invokeMethod<Map>('status');
      return Map<String, dynamic>.from(map ?? {});
    }
    if (Platform.isWindows) return WindowsEngine.instance.statusMap();
    return {'phase': 'disconnected'};
  }

  Future<List<Map<String, String>>> installedApps() async {
    if (!Platform.isAndroid) return const [];
    final raw = await _channel.invokeMethod<List>('listApps');
    return (raw ?? const [])
        .map((e) => Map<String, String>.from(e as Map))
        .toList();
  }

  Future<void> recoverNetwork() async {
    if (Platform.isWindows) return WindowsEngine.instance.recover();
    if (Platform.isAndroid || Platform.isIOS) {
      await _channel.invokeMethod('recover');
    }
  }

  /// Windows Xray path: the Xray core (spawned by `XrayEngine`) already
  /// serves a proven SOCKS5 listener; this puts the same device capture
  /// (WinTUN + egress gate, or the verified system proxy) in front of it
  /// that the Aether path uses. No-op off Windows.
  Future<void> startCaptureOnly(VpnSettings settings) async {
    if (Platform.isWindows) {
      return WindowsEngine.instance.startCaptureOnly(settings);
    }
  }

  /// Windows self-heal: undo a kill-switch block left behind by a
  /// hard-killed run. No-op off Windows.
  Future<void> sweepKillSwitch() async {
    if (Platform.isWindows) return WindowsEngine.instance.sweepKillSwitch();
  }

  Future<void> installUpdate(String path) async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('installApk', {'path': path});
      return;
    }
    if (Platform.isWindows) {
      // Phase 3.7: never through a shell — a crafted update filename
      // must not become a command line.
      await Process.start(path, const [], runInShell: false);
    }
  }

  Future<void> openBatterySettings() async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('openBattery');
    }
  }

  Future<void> openSystemVpnSettings() async {
    if (Platform.isAndroid || Platform.isIOS) {
      await _channel.invokeMethod('openVpnSettings');
    }
  }

  Future<bool> isElevated() async {
    if (Platform.isAndroid) return true;
    if (Platform.isWindows) return WindowsEngine.instance.isAdmin();
    return false;
  }

  Future<bool> isWifi() async {
    if (!Platform.isAndroid) return true;
    final ok = await _channel.invokeMethod<bool>('isWifi');
    return ok ?? true;
  }

  Future<bool> verifyApk(String path) async {
    if (!Platform.isAndroid) return true;
    final ok = await _channel.invokeMethod<bool>('verifyApk', {'path': path});
    return ok ?? false;
  }

  Future<void> saveNativePrefs(VpnSettings settings, {bool blocked = false}) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('savePrefs', {
      'autoConnect': settings.autoConnect,
      'lanShare': settings.lanShare,
      // A retired build must not be able to tunnel through a Quick Settings
      // tile or the boot receiver, which never go through the UI.
      'blocked': blocked,
    });
  }
}

/// Windows: spawns the tunnel core (`aether.exe`) with env-only config,
/// waits for a real SOCKS5 handshake, proves the data plane, then puts a
/// WinTUN full-device tunnel in front when running elevated — trying whichever
/// bridge (tun2socks, its Go 1.20 legacy build, or hev-socks5-tunnel) can
/// actually run on this Windows, and proving the device carries traffic before
/// calling it a VPN. See `windows_tun.dart` for why there is more than one.
class WindowsEngine {
  WindowsEngine._() {
    // Proxy changes are visible in the same live log as the core's output.
    WindowsSystemProxy.instance.onLog = (line) => _logs.add(line);
    // Crash-recovery anchor for the proxy snapshot, next to the
    // kill-switch snapshot file (see WindowsSystemProxy.rememberOriginal).
    WindowsSystemProxy.instance.stateDir = runtimeDir;
  }

  static final instance = WindowsEngine._();

  Process? _core;
  Process? _tun;
  final _logs = StreamController<String>.broadcast();

  /// Phase 4: start/startCaptureOnly/stop are serialized on one lock.
  /// A disconnect racing a connect (double-tap, watchdog vs user)
  /// used to interleave route removal, proxy restore and process
  /// kills with the next session's setup. Internal composition
  /// (start tearing the old session down first) calls the unlocked
  /// bodies directly — the lock is not reentrant.
  final _opLock = AsyncLock();

  /// Bumped synchronously by every public [stop] call. A start
  /// captures it at call time and aborts at its checkpoints when it
  /// changes: serialization alone would make a disconnect queued
  /// behind a 90 s start wait for capture to install, then tear it
  /// down — the tunnel would come up after the user cancelled it.
  int _stopGeneration = 0;

  /// Status events for the controller (see [PlatformEngine.events]).
  final _status = StreamController<Map<String, dynamic>>.broadcast();
  String _lastEmitted = '';
  EnginePhase phase = EnginePhase.disconnected;
  String message = '';
  String endpoint = '';
  String protocol = '';
  String lastError = '';
  String? _originalGw;
  int _socksPort = 1819;

  /// The SOCKS listener device traffic goes through: the hop's own listener
  /// in chain mode, else the tunnel's. The core's listener stays on
  /// [_socksPort] (the hop's upstream); everything the *device* uses — the
  /// traffic proof, the system proxy, the TUN bridge — uses this port.
  int _devicePort = 1819;
  bool _bypassLan = true;
  final _bypass = <String>{};

  /// True once [_bypassUpstreams] has installed the bypass routes: an
  /// endpoint IP discovered after that point needs its route installed
  /// immediately (see [_onLog]), not on the next connect.
  bool _bypassRoutesInstalled = false;
  final _lanBypass = <String>[];
  final _rangeRoutes = <String>[];
  String _runDir = '';

  /// The core's own traffic counters, parsed from its `--stats` line
  /// (`[=] up 1.2 MiB down 8.0 MiB uptime 00:01:31`). Windows has no bridge
  /// stats API, so this is the only byte source the dashboard has there.
  int downloadBytes = 0;
  int uploadBytes = 0;

  /// WinTUN adapter name we ask for. Windows may hand back "Voidrau 2" when a
  /// stale interface of that name is still registered, so the *real* name and
  /// index are discovered after the bridge starts and used from then on.
  static const String adapterBase = 'Voidrau';

  /// Adapter names used by earlier builds; cleaned up during network recovery so
  /// an upgraded install never leaves a dead interface behind.
  static const List<String> legacyAdapterBases = ['Nimbus', 'VoidrauVPN'];
  static const String tunIp = '198.18.0.1';
  static const String tunMask = '255.255.255.252';

  // Diagnostics: what the device VPN is actually running on, and — when it is
  // not — exactly why. Shown on the Diagnostics page.
  String tunBackend = '';
  String tunAdapter = '';
  int tunIndex = -1;
  String tunError = '';

  /// What the egress gate concluded about the device path's capture:
  /// `verified (<verdict>)` when the device egress was proven to leave
  /// through the tunnel, `unverified: <reason>` when the tunnel is up
  /// but the egress could not be proven (no probe could run, or the
  /// measurement was inconclusive), `—` when no gate ran (proxy mode,
  /// or before the first TUN attempt). Shown on the Diagnostics page.
  String egressState = '—';
  bool? _elevated;
  WindowsBuild _winBuild = WindowsBuild.unknown;
  final _tunTail = <String>[];
  int? _tunExit;
  List<String>? _defaultRouteDelete;

  /// The machine has a global IPv6 default route (detected per start).
  /// When true, TUN mode must capture or block IPv6 — an IPv4-only TUN
  /// leaves dual-stack traffic on the physical line while every IPv4
  /// probe stays green.
  bool _hasIpv6Default = false;

  /// We installed a `::/0` route via the TUN adapter this session and
  /// owe its removal on teardown.
  bool _ipv6RouteInstalled = false;

  /// Kill switch ("Fail closed"): armed from settings at start; engaged
  /// when the tunnel drops unexpectedly, disengaged on a proven
  /// reconnect, a user disconnect, or the startup sweep. See
  /// `windows_killswitch.dart`.
  WindowsKillSwitch? _ks;
  bool _killSwitchEnabled = false;

  /// True while [stop] is tearing down on purpose — the process-exit
  /// handlers must not mistake our own teardown for a tunnel drop and
  /// engage the kill switch against a user disconnect.
  bool _stopping = false;

  /// Extra upstream IPs to bypass before the default route goes in —
  /// the Xray path's worker/WARP endpoints, whose dials must not enter
  /// the TUN they feed. Empty on the Aether path.
  List<String> _extraBypassIps = const [];

  WindowsKillSwitch get _killSwitch => _ks ??=
      WindowsKillSwitch(stateDir: runtimeDir, onLog: _logLine);

  Stream<String> get logs => _logs.stream;

  /// Engine status as controller-shaped events (`type: status` plus
  /// [statusMap]). Emitted on every phase/message/endpoint/protocol
  /// change — in particular the moment the core or TUN bridge dies,
  /// instead of whenever the controller next polls.
  Stream<Map<String, dynamic>> get statusEvents => _status.stream;

  /// Whether a process exit should fail the live session: only the
  /// *current* core/bridge may do that (a previous session's process
  /// finishing its shutdown must not flip the fresh attempt to error
  /// or engage the kill switch against it), never during our own
  /// teardown, and only from a live phase. Pure, for unit tests.
  static bool exitShouldFailSession({
    required bool isCurrentProcess,
    required bool stopping,
    required EnginePhase phase,
  }) =>
      isCurrentProcess &&
      !stopping &&
      (phase == EnginePhase.connected ||
          phase == EnginePhase.connecting ||
          phase == EnginePhase.scanning);

  Map<String, dynamic> statusMap() => {
        'phase': phase.name,
        'message': message,
        'endpoint': endpoint,
        'protocol': protocol,
        'tunBackend': tunBackend,
        'download': downloadBytes,
        'upload': uploadBytes,
      };

  /// Elevation cannot change for the lifetime of a process, so the (cheap but
  /// still process-spawning) check runs once.
  ///
  /// It reads the integrity level from `whoami /groups` instead of `net
  /// session`: `net session` fails on any PC where the LanmanServer service is
  /// stopped or disabled, which used to make VoidrauVPN tell a real Administrator
  /// to "restart as Administrator" forever.
  Future<bool> isAdmin() async {
    final cached = _elevated;
    if (cached != null) return cached;
    final elevated = await Elevation.check();
    _elevated = elevated;
    return elevated;
  }

  /// Windows version, detected once (registry, `cmd /c ver` as fallback).
  Future<WindowsBuild> windowsBuild() async {
    if (!_winBuild.isKnown) _winBuild = await WindowsBuild.detect();
    return _winBuild;
  }

  /// Diagnostics snapshot for the UI.
  Map<String, String> tunInfo() => {
        'elevated': '${_elevated ?? false}',
        'windows': _winBuild.label,
        'backend': tunBackend.isEmpty ? '—' : tunBackend,
        'adapter': tunAdapter.isEmpty ? '—' : '$tunAdapter (#$tunIndex)',
        'error': tunError.isEmpty ? '—' : tunError,
        'egress': egressState,
      };

  /// Relaunches VoidrauVPN through the UAC prompt and closes this instance, so
  /// "run as Administrator for full VPN" is one tap instead of: find the exe,
  /// close the app, right-click, run as administrator, connect again.
  ///
  /// Handshake first (Phase 5.12): the elevated instance is passed a
  /// ready-file path and writes it as its first act in `main()`; this
  /// instance stops and exits only once that signal arrives. A declined
  /// UAC prompt, a PowerShell failure, or an elevated build that never
  /// starts therefore leaves this instance alive and usable instead of
  /// exiting into nothing.
  Future<bool> restartElevated() async {
    final exe = Platform.resolvedExecutable;
    final readyFile = File(p.join(
      runtimeDir,
      'elevated-ready-$pid-${DateTime.now().microsecondsSinceEpoch}.txt',
    ));
    try {
      if (await readyFile.exists()) await readyFile.delete();
    } catch (_) {
      // A stale signal file would be a false handshake; a unique name
      // per attempt already makes that vanishingly unlikely.
    }
    String psQuote(String v) => "'${v.replaceAll("'", "''")}'";
    final script = 'Start-Process -FilePath ${psQuote(exe)} -Verb RunAs '
        '-ArgumentList ${psQuote('${ElevatedHandshake.argPrefix}${readyFile.path}')}';
    try {
      final proc = await Process.start('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        script,
      ]);
      // Drain both pipes so a chatty PowerShell cannot block on a full
      // buffer while the UAC prompt waits for the user.
      final stderr = StringBuffer();
      final drained = Future.wait([
        proc.stdout.drain<void>(),
        proc.stderr
            .transform(utf8.decoder)
            .listen(stderr.write)
            .asFuture<void>(),
      ]);
      int code;
      try {
        // Generous: the user may take a while over the UAC prompt.
        code = await proc.exitCode.timeout(const Duration(minutes: 3));
      } on TimeoutException {
        proc.kill();
        _logLine('elevation timed out waiting for the UAC prompt');
        return false;
      }
      await drained;
      if (code != 0) {
        _logLine('elevation refused or failed: $stderr'.trim());
        return false;
      }
    } catch (e) {
      _logLine('elevation refused or failed: $e');
      return false;
    }
    final ready = await ElevatedHandshake.waitForReady(readyFile);
    try {
      if (await readyFile.exists()) await readyFile.delete();
    } catch (_) {}
    if (!ready) {
      _logLine('elevated instance did not signal readiness — staying open');
      return false;
    }
    // The elevated instance is up: leave the network exactly as we found
    // it and get out of its way (it needs the SOCKS port).
    await stop();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    exit(0);
  }

  /// Per-user writable working directory for the core. The identity files
  /// (aether.toml, aether-masque.toml, lastconn) must live here: writing them
  /// next to the exe under Program Files fails for non-admin users and the
  /// core then dies on startup — the classic "connect spins forever".
  String get runtimeDir {
    if (_runDir.isNotEmpty) return _runDir;
    final base = Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['APPDATA'] ??
        Directory.systemTemp.path;
    final dir = Directory(p.join(base, 'VoidrauVPN'));
    dir.createSync(recursive: true);
    _runDir = dir.path;
    return _runDir;
  }

  Future<void> start(VpnSettings settings, {Protocol? protocol}) {
    final stopGen = _stopGeneration;
    return _opLock.run(
        () => _startLocked(settings, protocol: protocol, stopGen: stopGen));
  }

  Future<void> _startLocked(VpnSettings settings,
      {Protocol? protocol, required int stopGen}) async {
    _killSwitchEnabled = settings.killSwitch;
    _extraBypassIps = const [];
    // A restart during recovery keeps the kill-switch block (and the
    // system proxy) in place: tearing capture down first is exactly the
    // leak window the kill switch exists to close. A fresh connect with
    // nothing engaged is unaffected either way.
    await _stopLocked(keepBlock: settings.killSwitch);
    // A stop queued behind this start cancels it (see _stopGeneration).
    if (stopGen != _stopGeneration) return;
    final proto = protocol ?? settings.protocol;
    final protoName = proto == Protocol.smart ? 'masque' : proto.name;
    this.protocol = protoName;
    lastError = '';
    phase = EnginePhase.scanning;
    message = 'Starting tunnel core';
    _emit();

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final coreFile = File(p.join(exeDir, 'aether.exe'));
    if (!coreFile.existsSync()) {
      // Fall back to the sidecar directory used in development.
      final sidecar = File(p.join(Directory.current.path, 'third_party',
          'windows', 'aether.exe'));
      if (!sidecar.existsSync()) {
        throw FileSystemException('aether.exe not found', coreFile.path);
      }
    }

    _socksPort = settings.socksPort;
    _devicePort = settings.devicePort;
    _bypassLan = settings.bypassLan;
    downloadBytes = 0;
    uploadBytes = 0;
    _bypass.clear();
    _lanBypass.clear();
    _rangeRoutes.clear();

    final env = CoreLaunch.environment(
      settings,
      override: proto,
      configPath: p.join(runtimeDir, 'aether.toml'),
    );
    // Psiphon/Tor helper binaries: fetch_cores.sh stages them in pt/ beside
    // aether.exe. The core finds ./pt on its own only when its working
    // directory is the exe dir — ours is runtimeDir — so point at them
    // explicitly when they are there. Without them Psiphon dies at startup
    // and Tor can only use plain bridges.
    final ptDir = coreFile.existsSync()
        ? p.join(exeDir, 'pt')
        : p.join(Directory.current.path, 'third_party', 'windows', 'pt');
    final psiphonBin = File(p.join(ptDir, 'psiphon-tunnel-core.exe'));
    if (psiphonBin.existsSync()) {
      env['AETHER_PSIPHON_BIN'] = psiphonBin.path;
    }
    final lyrebirdBin = File(p.join(ptDir, 'lyrebird.exe'));
    if (lyrebirdBin.existsSync()) {
      env['AETHER_TOR_PT'] = 'obfs4=${lyrebirdBin.path}';
      env['AETHER_TOR_PT_DIR'] = ptDir;
    }
    final corePath = coreFile.existsSync()
        ? coreFile.path
        : p.join(Directory.current.path, 'third_party', 'windows',
            'aether.exe');
    // Heal a machine already stuck with an orphaned helper (crash,
    // force-close, or an older build): a leftover psiphon holds the
    // BoltDB datastore lock in runtimeDir and the new core's psiphon
    // would time out opening it. stop() above only knows about *this*
    // process's core; the sweep is path-scoped to this install.
    await _sweepLeftoverHelpers();
    _coreExited = false;
    _core = await Process.start(
      corePath,
      const [], // env-only configuration (the core's contract)
      workingDirectory: runtimeDir,
      environment: {...Platform.environment, ...env},
    );
    // Capture this session's process identity (Phase 4): the previous
    // core's late exit/log lines must not fail or relabel the fresh
    // attempt — the handler used to capture no identity at all, so a
    // stale exit flipped the new session to error and engaged the
    // kill switch against it. Same identical() pattern the TUN
    // bridge and XrayEngine already used.
    final core = _core!;
    core.stdout.transform(utf8.decoder).listen((chunk) {
      if (identical(_core, core)) _onLog(chunk);
    });
    core.stderr.transform(utf8.decoder).listen((chunk) {
      if (identical(_core, core)) _onLog(chunk);
    });
    core.exitCode.then((code) {
      if (!identical(_core, core)) return; // stale session's core
      _coreExited = true;
      if (exitShouldFailSession(
        isCurrentProcess: true,
        stopping: _stopping,
        phase: phase,
      )) {
        phase = EnginePhase.error;
        message = lastError.isEmpty ? 'Tunnel core exited ($code)' : lastError;
        _emit();
        // Unexpected drop: block device traffic until the watchdog's
        // reconnect proves capture again (or the user disconnects).
        unawaited(engageKillSwitch());
      }
    });

    // A standalone Psiphon/Tor mode or a reverse hop is a slow starter
    // (Psiphon gets up to 180 s, Tor's bootstrap plus bridges a minute or
    // two); the plain 90 s SOCKS wait would cut it off mid-bootstrap.
    final slowHop = CoreLaunch.isSlowHop(settings);
    final ready = await _waitSocks(
        slowHop ? const Duration(seconds: 240) : const Duration(seconds: 90),
        stopGen: stopGen);
    if (!ready) {
      lastError = lastError.isEmpty
          ? 'SOCKS5 listener did not start (gateway scan found nothing)'
          : lastError;
      phase = EnginePhase.error;
      message = lastError;
      _emit();
      await _stopLocked(keepBlock: _killSwitchEnabled);
      return;
    }

    // Proving traffic is the difference between "connected" and "the core
    // opened a listener for a tunnel that carries nothing" (the reference
    // proven-data-plane gate). In chain mode the proof goes through the
    // HOP's listener: the tunnel alone proves nothing about the device
    // path, and a hop that never serves must fail the connect here — with
    // its own name on the error — instead of publishing "connected" on a
    // WARP exit.
    phase = EnginePhase.connecting;
    message = 'Verifying the tunnel';
    _emit();
    try {
      // A slow hop needs more than the default two 10 s probes: its first
      // traffic can legitimately take minutes.
      await SocksProbe.prove(
        port: _devicePort,
        attempts: slowHop ? 6 : 2,
        timeout: slowHop
            ? const Duration(seconds: 30)
            : const Duration(seconds: 10),
      );
    } catch (e) {
      // The core's listener already answered (_waitSocks passed), so in
      // chain mode a failed proof means the hop never served — not a dead
      // tunnel. Name it, so the user does not retry the wrong thing.
      final chainHop = CoreLaunch.isChainHop(settings);
      lastError = chainHop
          ? '${CoreLaunch.isPsiphon(settings) ? 'Psiphon' : 'Tor'} second hop did not start in time'
          : 'tunnel carries no traffic';
      phase = EnginePhase.error;
      message = chainHop ? lastError : '$e';
      _emit();
      await _stopLocked(keepBlock: _killSwitchEnabled);
      return;
    }

    // Cancelled while proving: do not install capture the queued
    // stop would only have to remove again.
    if (stopGen != _stopGeneration) {
      await _stopLocked(keepBlock: _killSwitchEnabled);
      return;
    }
    await _capture(settings, exeDir);
  }

  /// Device capture for a SOCKS5 listener that is already proven — the
  /// Xray-on-Windows path (`XrayEngine` spawns xray.exe, the controller
  /// proves its SOCKS, then this puts the WinTUN/proxy capture in front
  /// of it). Xray serves device traffic on its own SOCKS port, so the
  /// device port is the SOCKS port here (no hop listener exists).
  Future<void> startCaptureOnly(VpnSettings settings) {
    final stopGen = _stopGeneration;
    return _opLock.run(() => _startCaptureOnlyLocked(settings, stopGen));
  }

  Future<void> _startCaptureOnlyLocked(
      VpnSettings settings, int stopGen) async {
    _killSwitchEnabled = settings.killSwitch;
    _socksPort = settings.socksPort;
    _devicePort = settings.socksPort;
    _bypassLan = settings.bypassLan;
    _extraBypassIps = await _resolveBypassIps(settings);
    phase = EnginePhase.connecting;
    message = 'Verifying the tunnel';
    _emit();
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    // Serverless dials direct by design (freedom outbound): behind a TUN
    // its own sockets would loop back into itself, because Windows has
    // no per-process tunnel exclusion like Android's UID rule. Proxy
    // capture is the honest equivalent — apps ride the SOCKS, Xray's
    // own dials stay direct.
    final forceProxy = settings.xrayMode == XrayMode.serverless &&
        settings.mode == ConnectionMode.vpn;
    if (forceProxy) {
      _logLine('Xray serverless on Windows uses proxy capture — a TUN '
          'would loop its direct dials back into itself');
    }
    if (stopGen != _stopGeneration) return; // cancelled; stop is queued
    await _capture(settings, exeDir, forceProxy: forceProxy);
  }

  /// Upstream IPs the Xray core will dial that must bypass the TUN:
  /// the worker domain's addresses (Worker mode) and the WARP endpoint
  /// IPs (WARP mode).
  ///
  /// Phase 3.7: the Worker domain is resolved over DoH (HTTPS to
  /// 1.1.1.1/1.0.0.1), never the ISP resolver — a plain lookup leaks
  /// the Worker hostname to the line and a poisoned answer would
  /// bypass-route an attacker's IP (or miss the real one and loop the
  /// core into its own TUN). Xray's own config already resolves via
  /// the same DoH servers (see XrayConfigBuilder dns), so both sides
  /// see the same anycast answers in practice. Periodic re-resolution
  /// / pinning the IP into the outbound is deferred (see Phase 3
  /// report): anycast drift is handled by reconnect, as before.
  Future<List<String>> _resolveBypassIps(VpnSettings settings) async {
    final ips = <String>{};
    if (settings.xrayMode == XrayMode.worker) {
      final domain = settings.workerDomain.trim();
      if (domain.isNotEmpty) {
        ips.addAll(await _resolveViaDoh(domain));
      }
    }
    if (settings.xrayMode == XrayMode.warp) {
      final ipRe = RegExp(r'(\d{1,3}(?:\.\d{1,3}){3})');
      for (final ep in settings.warpEndpoints) {
        final m = ipRe.firstMatch(ep);
        if (m != null) ips.add(m.group(1)!);
      }
    }
    if (ips.isNotEmpty) {
      _logLine('xray upstreams bypass the TUN: ${ips.join(', ')}');
    }
    return ips.toList();
  }

  /// A records for [domain] via DNS-over-HTTPS JSON API. Empty on any
  /// failure (logged) — never falls back to the system resolver.
  Future<List<String>> _resolveViaDoh(String domain) async {
    for (final server in const ['1.1.1.1', '1.0.0.1']) {
      try {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 6);
        try {
          client.findProxy = (_) => 'DIRECT';
          final uri = Uri.https(server, '/dns-query', {
            'name': domain,
            'type': 'A',
          });
          final request = await client
              .getUrl(uri)
              .timeout(const Duration(seconds: 6));
          request.headers.set('accept', 'application/dns-json');
          final response =
              await request.close().timeout(const Duration(seconds: 6));
          if (response.statusCode != 200) continue;
          final body = await response
              .transform(utf8.decoder)
              .join()
              .timeout(const Duration(seconds: 6));
          final found = parseDohIpv4(body);
          if (found.isNotEmpty) return found;
        } finally {
          client.close(force: true);
        }
      } catch (e) {
        _logLine('xray worker DoH resolve via $server failed: $e');
      }
    }
    _logLine('xray worker resolve failed ($domain): no DoH answer');
    return const [];
  }

  /// IPv4 A records out of a DoH JSON answer. Only type-1 answers with
  /// a dotted-quad value count; CNAMEs and garbage are ignored. Pure,
  /// for unit tests.
  static List<String> parseDohIpv4(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map) return const [];
      final answers = json['Answer'];
      if (answers is! List) return const [];
      final out = <String>{};
      for (final a in answers) {
        if (a is! Map || a['type'] != 1) continue;
        final data = '${a['data'] ?? ''}'.trim();
        final parts = data.split('.');
        if (parts.length == 4 &&
            parts.every((o) {
              final n = int.tryParse(o);
              return n != null && n >= 0 && n <= 255;
            })) {
          out.add(data);
        }
      }
      return out.toList();
    } catch (_) {
      return const [];
    }
  }

  /// The capture half of a connect, shared by the Aether path ([start],
  /// after its SOCKS proof) and the Xray path ([startCaptureOnly]):
  /// system-proxy snapshot, then proxy mode, the non-elevated proxy
  /// fallback, or the full WinTUN device VPN with its egress gate.
  ///
  /// The tunnel is proven. From here on the Windows system proxy follows
  /// the app's on/off state: snapshot whatever the user had, then take it
  /// (proxy mode) or give it back (device VPN — with a stale manual proxy
  /// active, WinINET apps would shortcut the tunnel through the raw SOCKS
  /// listener, so a full device VPN must run proxy-free).
  Future<void> _capture(VpnSettings settings, String exeDir,
      {bool forceProxy = false}) async {
    final proxy = WindowsSystemProxy.instance;
    await proxy.rememberOriginal();

    _hasIpv6Default = await _detectIpv6Default();
    if (_hasIpv6Default) {
      _logLine('IPv6 default route present on this machine');
    }

    if (settings.mode == ConnectionMode.proxy || forceProxy) {
      final proxyOk = await proxy.enableOurs(_devicePort);
      if (_hasIpv6Default) {
        _logLine('IPv6 default route present — proxy mode does not '
            'capture IPv6; use device VPN mode for full capture');
      }
      // Capture verified: the recovery block (if any) has done its job.
      if (proxyOk) await _killSwitch.disengage();
      phase = EnginePhase.connected;
      // The SOCKS listener itself is proven (prove() above), so proxy
      // mode stays connected even when the system-proxy write fails —
      // but the message must not claim a capture that never landed.
      message = proxyOk
          ? 'SOCKS5 127.0.0.1:$_devicePort — system proxy on'
          : 'SOCKS5 127.0.0.1:$_devicePort — system proxy could not be '
              'set; point apps at it manually';
      if (!proxyOk) tunError = 'system proxy could not be set';
      _emit();
      return;
    }

    final admin = await isAdmin();
    final win = await windowsBuild();
    if (!admin) {
      // Honest degradation: no TUN without elevation, so the system proxy
      // is what keeps the machine tunneled. Tell the user exactly what to
      // do instead of silently lying about a TUN.
      tunError = 'not running as Administrator — WinTUN needs elevation';
      await _proxyFallback(
        message:
            'SOCKS5 127.0.0.1:$_devicePort (system proxy) — tap "Run as Administrator" for full device VPN',
      );
      return;
    }
    final directRules =
        SplitRules.coreDirectEntries(settings, windows: true);
    final dropped = SplitRules.normalize(settings.routeDirect).length -
        directRules.length;
    if (dropped > 0) {
      _logLine(
          'split tunneling: $dropped name-based rule(s) are Android-only — '
          'Windows needs an address (a route cannot name a domain)');
    }
    if (directRules.isNotEmpty) {
      _logLine('split tunneling: direct ${directRules.join(', ')}');
    }

    // The line's own address, measured before any capture exists: the
    // reference the egress gate below compares the device path against.
    // Best effort — a filtered line may not answer a direct probe at
    // all, and the gate then requires an exact match with the tunnel
    // exit instead of the not-the-raw-line test.
    //
    // "Before any capture exists" has to be proven, not assumed: a
    // previous session's TUN can linger past stop() (its adapter is
    // only awaited ~2.4 s), and an address measured through it is the
    // tunnel's exit, not the line's — the gate would then read a
    // healthy tunnel as a leak (device == tunnel == "raw"). So sweep
    // orphans first, and if a tunnel route is still in the table
    // afterwards, do not trust a measurement taken now at all.
    await _sweepStaleAdapters();
    String? rawIp;
    if (Netsh.hasDefaultRoute(await _routeTable(), tunIp)) {
      _logLine('raw line address not measured — a tunnel route is still '
          'in the table; the gate will require an exact tunnel match');
    } else {
      try {
        rawIp = (await SocksProbe.rawInfo()).ip;
        _logLine('raw line address: $rawIp');
      } catch (e) {
        AppLog.report('engine.rawInfo', e);
      }
    }

    final ok = await _startTun(exeDir, settings);
    if (!ok) {
      await _proxyFallback(
        message: lastError.isEmpty
            ? 'SOCKS5 127.0.0.1:$_devicePort (device VPN unavailable, system proxy on)'
            : '$lastError — system proxy on',
      );
      return;
    }
    // A negative DNS entry cached *before* the tunnel came up ("could
    // not find host" from the broken mapdns era) would keep failing
    // lookups even with working DNS — clear it now that the TUN is up.
    await _flushDns();
    // Full device tunnel: every app rides the TUN adapter directly, so the
    // system proxy goes back to off — no proxy to set, everything through
    // the VPN device.
    if (!await proxy.clearOurs()) {
      _logLine('warning: could not clear the system proxy — WinINET apps '
          'may shortcut the TUN through a stale proxy');
    }
    // Phase 3.3: the kill-switch block stays engaged through the
    // egress gate below. Disengaging here (the old behaviour) left up
    // to ~26 s of probes during which a TUN that routes nowhere sent
    // the whole machine direct while the UI said connected. The probe
    // itself still runs: this app's own executable is on the block's
    // allow list (see _killSwitchExePaths), so only the measurement
    // and the core can leave; everything else stays blocked until the
    // gate decides. Disengage happens after the gate (tunFail == null)
    // or inside the proxy fallback.

    // Egress gate: an adapter that exists and a default route that is
    // installed are not the same thing as traffic that leaves through the
    // tunnel. A TUN whose default route loses the metric race (or points
    // nowhere) keeps every SOCKS probe green while the machine's own
    // traffic goes direct — the UI shows the tunnel exit, every site
    // shows the user's real IP. So measure the egress of the device path
    // itself and compare it with the tunnel exit and the raw line address
    // before claiming a system VPN. A proven leak tears the TUN down and
    // degrades to the verified system proxy instead of publishing
    // "connected" over an uncaptured machine.
    //
    // The probe is DNS-independent: HTTPS IP-literal trace endpoints
    // first (no lookup at all), the hostname target only as a last
    // resort. v1.9.0 probed plain HTTP first, but
    // `http://1.1.1.1/cdn-cgi/trace` answers 301 with an HTML body that
    // carries no `ip=` line, so the IP-literal attempt could never parse
    // an egress and the gate fell through to DNS — which on a filtered
    // line answers WSANO_DATA (errno 11004) and killed a tunnel that may
    // have been fine. A probe that cannot run at all is a measurement
    // failure, not a leak: it leaves the tunnel up with an explicit
    // "egress unverified" state instead of tearing it down. The gate's
    // strictness is server-tunable (remote config `gate`: enforce /
    // warn / off) so a misfiring gate can be softened without a release.
    final gateCfg = RemoteConfigService.instance.current.gate;
    String? tunFail;
    if (gateCfg.mode == GateMode.off) {
      _logLine('egress gate off (remote config) — capture unverified');
      egressState = 'unverified: gate off (remote config)';
    } else {
      // Precondition: the tunnel's default route must actually win the
      // metric race. A default route that is present but loses (or that
      // another program removed after install) makes the probe go direct
      // no matter how healthy the tunnel is — that is a capture failure,
      // not a leak, and it gets its own honest reason instead of the
      // leak banner.
      final table = await _routeTable();
      if (!Netsh.tunDefaultWins(table, tunIp)) {
        _logLine('egress gate: the tunnel default route does not win '
            '(table: ${_defaultRouteSnapshot(table)}) — capture cannot '
            'be proven');
        tunFail = 'default route through the tunnel does not win the '
            'metric race — device traffic leaves direct';
      } else {
        // Keep/teardown table lives in EgressGate.decide (pure, tested);
        // the engine only renders the outcome's log lines here. A single
        // leaky reading never tears the tunnel down on its own — see
        // [_confirmEgressLeak].
        var measured = await _measureEgress(gateCfg, rawIp);
        if (measured.decision.outcome == EgressGateOutcome.teardownLeak) {
          measured = await _confirmEgressLeak(gateCfg, rawIp, measured);
        }
        final decision = measured.decision;
        switch (decision.outcome) {
          case EgressGateOutcome.warnLeak:
            _logLine('egress gate WARN-ONLY: device traffic bypasses the '
                'tunnel (egress ${measured.result.ip} is the raw line address) — '
                'tunnel kept up per remote config');
            egressState = decision.egressState;
          case EgressGateOutcome.teardownLeak:
            _logLine('default routes: '
                '${defaultRouteSnapshot(await _routeTable())}');
            tunFail = decision.tunFail;
          case EgressGateOutcome.unverified:
            // Measured but inconclusive (e.g. a v6 egress next to v4
            // references): keep the tunnel, mark it unverified.
            _logLine('default routes: '
                '${defaultRouteSnapshot(await _routeTable())}');
            egressState = decision.egressState;
          case EgressGateOutcome.verified:
            egressState = decision.egressState;
          case EgressGateOutcome.gateOff:
          case EgressGateOutcome.probeFailed:
            // Gate-off is handled above; a failed probe reaches here
            // from [_measureEgress] with its explicit unverified state.
            egressState = decision.egressState;
        }
      }
    }
    if (tunFail == null) {
      // Gate decided the tunnel captures (verified, unverified, or
      // warn-only per remote config): the recovery block has done its
      // job. The DNS check below runs unblocked, as before.
      await _killSwitch.disengage();
    }
    // DNS check: the egress gate proves *routing* with IP literals that
    // need no DNS at all — so a tunnel whose DNS is dead still passed it
    // ("verified" while no site opened, field case 2026-12-08). Resolve
    // a real hostname through the system resolver — the exact path that
    // was broken — and require a usable, non-fake answer. A DNS-dead
    // tunnel is reported unverified, never "verified/connected". Like
    // the gate, a measurement failure keeps the tunnel up; only a proven
    // leak tears it down. Skipped when the gate is off (no verification
    // at all, per remote config).
    if (tunFail == null && gateCfg.mode != GateMode.off) {
      final dns = await SocksProbe.proveDns();
      if (dns.ip != null) {
        _logLine('DNS through the tunnel: ${dns.detail}');
      } else {
        _logLine('DNS check FAILED through the tunnel: ${dns.detail} — '
            'tunnel kept up, egress UNVERIFIED');
        egressState = 'unverified: DNS resolution failed (${dns.detail})';
      }
    }
    if (tunFail != null) {
      _logLine('device VPN egress gate failed: $tunFail');
      await _removeRoutes();
      await _killTun();
      await _awaitAdapterGone();
      tunBackend = '';
      tunError = tunFail;
      // The TUN is gone and nothing captures yet: if the kill switch is
      // armed, block again until the proxy fallback lands (it disengages
      // on success).
      if (_killSwitchEnabled) await engageKillSwitch();
      await _proxyFallback(
        message:
            'device VPN did not carry traffic on ${win.label} — SOCKS5 system proxy on',
      );
      return;
    }

    phase = EnginePhase.connected;
    message = egressState.startsWith('unverified')
        ? 'System VPN active — $tunBackend (egress unverified)'
        : 'System VPN active — $tunBackend';
    _emit();
  }

  /// One egress measurement: the device path's egress, the tunnel exit
  /// through the SOCKS listener, and the gate's verdict on the pair.
  /// [excludeProbeTargets] skips probe targets already shown to be
  /// routed out of the tunnel (see [_confirmEgressLeak]): URL hosts
  /// and literal IPs alike. Never throws: a measurement that could
  /// not run at all comes back as a probeFailed decision, not an
  /// exception.
  Future<({EgressGateDecision decision, DeviceEgressResult result})>
      _measureEgress(
    GateConfig gateCfg,
    String? rawIp, {
    Set<String> excludeProbeTargets = const {},
  }) async {
    final base = gateCfg.probes.isEmpty
        ? SocksProbe.defaultEgressProbeUrls
        : gateCfg.probes;
    final urls = excludeProbeTargets.isEmpty
        ? (gateCfg.probes.isEmpty ? null : gateCfg.probes)
        : base
            .where((u) =>
                !excludeProbeTargets.contains(Uri.tryParse(u)?.host ?? ''))
            .toList();
    if (urls != null && urls.isEmpty) {
      // Every probe target is bypassed: there is nothing left to
      // measure with, and handing an empty list to deviceExitDetailed
      // would silently fall back to the built-ins — including the very
      // target just excluded. Unverified, tunnel kept.
      _logLine('egress probe: all probe targets are bypassed — nothing '
          'to measure; tunnel kept up, egress UNVERIFIED');
      return (
        decision: const EgressGateDecision(
          outcome: EgressGateOutcome.unverified,
          verdict: EgressVerdict.unknown,
          egressState: 'unverified: egress probe targets bypassed',
        ),
        result: const DeviceEgressResult(
            attempts: ['all egress probe targets bypassed']),
      );
    }
    final res = await SocksProbe.deviceExitDetailed(probeUrls: urls);
    for (final a in res.attempts) {
      _logLine('egress probe: $a');
    }
    if (res.ip == null || res.ip!.isEmpty) {
      // Nothing could be measured: keep the tunnel, say so loudly.
      _logLine('device egress probe failed: no probe could run — '
          'tunnel kept up, egress UNVERIFIED');
      return (
        decision: const EgressGateDecision(
          outcome: EgressGateOutcome.probeFailed,
          verdict: EgressVerdict.probeFailed,
          egressState: 'unverified: all egress probes failed',
        ),
        result: res,
      );
    }
    final deviceIp = res.ip!;
    String? tunnelIp;
    try {
      tunnelIp = (await SocksProbe.exitInfo(port: _devicePort)).ip;
    } catch (e) {
      AppLog.report('engine.exitInfo', e);
    }
    final decision = EgressGate.decide(
      mode: gateCfg.mode,
      deviceIp: deviceIp,
      tunnelIp: tunnelIp,
      rawIp: rawIp,
    );
    _logLine('device egress $deviceIp, tunnel exit ${tunnelIp ?? '?'}, '
        'raw line ${rawIp ?? '?'} → ${decision.verdict}');
    return (decision: decision, result: res);
  }

  /// Second opinion on a teardown verdict from [_measureEgress].
  ///
  /// A single leaky reading is not a proven leak. Two things can fake
  /// one, and both are checked here before anything is torn down:
  ///
  /// 1. The probe target itself may be routed out of the tunnel: a
  ///    bypass route for the probe's own address (installed by the
  ///    engine's upstream bypass, a core log line, or a user split
  ///    rule) sends the probe direct, and its answer says nothing
  ///    about the tunnel. Such a reading is invalid, so the leak is
  ///    re-measured without that target instead.
  /// 2. The probe may have raced the routes settling: the verdict is
  ///    confirmed by a fresh measurement after a short delay, and only
  ///    a leak that reproduces tears the tunnel down
  ///    ([EgressGate.confirmLeak]).
  Future<({EgressGateDecision decision, DeviceEgressResult result})>
      _confirmEgressLeak(
    GateConfig gateCfg,
    String? rawIp,
    ({EgressGateDecision decision, DeviceEgressResult result}) first,
  ) async {
    final bypassed = await _bypassedProbeTarget(first.result);
    if (bypassed != null) {
      _logLine('egress probe target $bypassed is bypassed via the '
          'physical gateway — the leak reading is invalid; re-probing '
          'without it');
      // Exclude the target by IP and by URL host alike: a bypassed
      // hostname target must not come back under its own name.
      final firstHost = Uri.tryParse(first.result.probeUrl ?? '')?.host ?? '';
      final excluded = {
        bypassed,
        if (firstHost.isNotEmpty) firstHost,
      };
      final second = await _measureEgress(gateCfg, rawIp,
          excludeProbeTargets: excluded);
      if (second.decision.outcome == EgressGateOutcome.teardownLeak) {
        final again = await _bypassedProbeTarget(second.result);
        if (again != null) {
          _logLine('egress probe target $again is also bypassed — the '
              'leak cannot be measured; keeping the tunnel, unverified');
          return (
            decision: EgressGateDecision(
              outcome: EgressGateOutcome.unverified,
              verdict: EgressVerdict.unknown,
              egressState:
                  'unverified: egress probe targets bypassed ($bypassed, $again)',
            ),
            result: second.result,
          );
        }
      }
      return second;
    }
    _logLine('egress gate: leak reported — confirming with a second '
        'measurement before tearing the tunnel down');
    await Future<void>.delayed(const Duration(seconds: 3));
    final second = await _measureEgress(gateCfg, rawIp);
    return (
      decision: EgressGate.confirmLeak(first.decision, second.decision),
      result: second.result,
    );
  }

  /// The probe target behind [result]'s reading, when that target is
  /// routed out of the tunnel instead of through it — null otherwise.
  /// A literal target's address is its URL host; a hostname target is
  /// resolved (best effort) through the system resolver. A reading
  /// taken via such a target cannot prove a leak: the probe never rode
  /// the tunnel, so its answer is the line's address by construction.
  Future<String?> _bypassedProbeTarget(DeviceEgressResult res) async {
    final url = res.probeUrl;
    if (url == null || url.isEmpty) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    var targetIp = InternetAddress.tryParse(uri.host)?.address;
    targetIp ??= await _resolveHost(uri.host);
    if (targetIp == null) return null;
    final row = Netsh.routeForDestination(
        Netsh.parseRouteLines(await _routeTable()), targetIp);
    if (row == null) return null;
    // Via the tunnel when the winning row's interface is the TUN address.
    if (row.interfaceAddress == tunIp || row.gateway == tunIp) return null;
    return targetIp;
  }

  /// One IPv4 address for [host], best effort — null when the resolver
  /// cannot answer. Only used to tie a hostname probe target to the
  /// route table; a failure means "cannot judge", never an error.
  Future<String?> _resolveHost(String host) async {
    try {
      final addrs = await InternetAddress.lookup(host)
          .timeout(const Duration(seconds: 5));
      for (final a in addrs) {
        if (a.type == InternetAddressType.IPv4) return a.address;
      }
    } catch (e) {
      AppLog.report('engine.dnsLookup', e);
    }
    return null;
  }

  /// The honest degradation when no TUN captures the device: the system
  /// proxy, *verified*. When even that cannot be set, nothing captures
  /// traffic — claiming "connected" then is exactly the leak where every
  /// site shows the user's real IP under a green UI — so the connect
  /// fails loudly instead of publishing a capture that never landed.
  Future<void> _proxyFallback({required String message}) async {
    if (_hasIpv6Default) {
      _logLine('IPv6 default route present — the system proxy does not '
          'capture IPv6; run as Administrator for full device VPN');
    }
    final proxyOk = await WindowsSystemProxy.instance.enableOurs(_devicePort);
    if (!proxyOk) {
      lastError = 'could not set the system proxy — traffic is not protected';
      tunError = lastError;
      phase = EnginePhase.error;
      this.message = lastError;
      _emit();
      await _stopLocked(keepBlock: _killSwitchEnabled);
      return;
    }
    // The verified proxy captures WinINET traffic again — recovery over.
    await _killSwitch.disengage();
    phase = EnginePhase.connected;
    this.message = message;
    _emit();
  }

  /// Tears the session down. [keepBlock] is the recovery variant: the
  /// kill-switch block (and a system proxy still pointing at the dead
  /// listener) stay in place so traffic cannot leak direct while the
  /// watchdog re-dials — the next proven capture disengages them. A
  /// user disconnect always passes false.
  Future<void> stop({bool keepBlock = false}) {
    _stopGeneration++;
    return _opLock.run(() => _stopLocked(keepBlock: keepBlock));
  }

  Future<void> _stopLocked({bool keepBlock = false}) async {
    try {
      await _stopBody(keepBlock: keepBlock);
    } finally {
      // A teardown that throws must not leave _stopping latched: it
      // suppresses the kill switch and every later exit handler.
      _stopping = false;
    }
  }

  Future<void> _stopBody({bool keepBlock = false}) async {
    _stopping = true;
    if (phase == EnginePhase.connected ||
        phase == EnginePhase.connecting ||
        phase == EnginePhase.scanning ||
        phase == EnginePhase.reconnecting) {
      phase = EnginePhase.disconnecting;
      _emit();
    }
    final core = _core;
    _core = null;

    // Routes go first: while the default route still points at the TUN,
    // killing the bridge would leave the machine with no way out at all.
    await _removeRoutes(forgetUpstreams: true);
    await _killTun();
    // Kill the core *and its helpers*. Dart's kill reaches only the core
    // process itself; the psiphon/lyrebird children it spawned would
    // orphan and keep the BoltDB datastore lock in runtimeDir, breaking
    // every later launch ("psiphon stopped before it was ready"). So:
    // graceful signal first, a short wait for a cooperative exit, then a
    // tree-kill while the parent is still there to walk, then the
    // path-scoped sweep for anything already orphaned.
    try {
      core?.kill(ProcessSignal.sigterm);
    } catch (_) {}
    if (core != null) {
      try {
        await core.exitCode.timeout(const Duration(milliseconds: 800));
      } catch (_) {}
      try {
        await Process.run('taskkill', ProcessSweep.taskkillArgs(core.pid));
      } catch (e) {
        _logLine('core tree-kill failed: $e');
      }
      try {
        core.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
    await _sweepLeftoverHelpers();
    await _awaitAdapterGone();
    if (!keepBlock) {
      // User disconnect (or recovery): the block has served its purpose.
      await _killSwitch.disengage();
      // Disconnect means proxy flow stops too: hand the system proxy back to
      // whatever it was before VoidrauVPN, so the machine is left direct (or with
      // the user's own proxy) instead of pointing at a dead listener.
      await WindowsSystemProxy.instance.restore(ourPort: _devicePort);
    }
    // keepBlock: the proxy stays pointed at the dead listener on purpose —
    // WinINET apps fail closed while the watchdog re-dials, exactly like
    // Android's TUN staying up across core restarts.
    tunBackend = '';
    tunAdapter = '';
    tunIndex = -1;
    phase = EnginePhase.disconnected;
    message = '';
    endpoint = '';
    _stopping = false;
    _emit();
  }

  /// Engages the kill-switch block when armed. Needs Administrator —
  /// in TUN mode the process is elevated by definition; without it the
  /// block cannot be installed and the log says so (proxy mode still
  /// fails closed for WinINET apps via the dead listener).
  Future<void> engageKillSwitch() async {
    if (!_killSwitchEnabled || _stopping) return;
    if (!await isAdmin()) {
      _logLine('kill switch: needs Administrator — traffic is NOT '
          'firewall-blocked (proxy capture only)');
      return;
    }
    await _killSwitch.engage(_killSwitchExePaths());
  }

  /// Executables the kill switch lets through so the tunnel can
  /// re-dial while everything else is blocked: this install's cores
  /// (the same path-scoped list the orphan sweep uses).
  List<String> _killSwitchExePaths() => [
        // This app itself: the egress-gate probe and licence checks run
        // in-process and must be able to measure/re-dial while the block
        // is held through verification (Phase 3.3). Every other app
        // stays blocked.
        Platform.resolvedExecutable,
        ..._helperExePaths(),
      ];

  /// Startup / recovery sweep for a kill-switch block left behind by a
  /// hard-killed run (see [WindowsKillSwitch.sweep]).
  Future<void> sweepKillSwitch() => _killSwitch.sweep();

  /// Full paths of this install's core and pt helpers — the exact
  /// executables the orphan sweep may stop. Mirrors the resolution in
  /// [start] (installed layout first, dev sidecar as fallback).
  List<String> _helperExePaths() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final installed = File(p.join(exeDir, 'aether.exe')).existsSync();
    final corePath = installed
        ? p.join(exeDir, 'aether.exe')
        : p.join(
            Directory.current.path, 'third_party', 'windows', 'aether.exe');
    final ptDir = installed
        ? p.join(exeDir, 'pt')
        : p.join(Directory.current.path, 'third_party', 'windows', 'pt');
    return [
      corePath,
      p.join(ptDir, 'psiphon-tunnel-core.exe'),
      p.join(ptDir, 'lyrebird.exe'),
      // The Xray core is a sibling sidecar: an orphaned xray.exe would
      // hold the SOCKS port against the next launch exactly like an
      // orphaned psiphon holds its datastore.
      installed
          ? p.join(exeDir, 'xray.exe')
          : p.join(Directory.current.path, 'third_party', 'windows',
              'xray.exe'),
    ];
  }

  /// Stops leftover core/helper processes from *this* install whose
  /// parent is already gone (crash, force-close, or an older build's
  /// orphan). An orphaned psiphon keeps the BoltDB datastore lock in
  /// [runtimeDir], so without this sweep every later launch dies with
  /// "psiphon stopped before it was ready". Path-scoped only (see
  /// [ProcessSweep]); every failure is logged, never thrown.
  Future<void> _sweepLeftoverHelpers() async {
    try {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        ProcessSweep.sweepScript(_helperExePaths()),
      ]);
      final out = '${r.stdout}'.trim();
      if (out.isNotEmpty) {
        for (final line in out.split('\n')) {
          _logLine('leftover helper stopped: ${line.trim()}');
        }
      }
      if (r.exitCode != 0) {
        _logLine('helper sweep exited ${r.exitCode}: ${r.stderr}'.trim());
      }
    } catch (e) {
      _logLine('helper sweep failed: $e');
    }
  }

  /// Terminates the TUN bridge. The WinTUN adapter is owned by the process, so
  /// closing it removes the adapter — no `netsh ... admin=disable` needed (that
  /// is what left a stale "Voidrau" interface behind and made the next session
  /// land on "Voidrau 2").
  Future<void> _killTun() async {
    final tun = _tun;
    _tun = null;
    _tunExit = null;
    if (tun == null) return;
    try {
      tun.kill(ProcessSignal.sigterm);
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 400));
    try {
      tun.kill(ProcessSignal.sigkill);
    } catch (_) {}
    try {
      await tun.exitCode.timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// Confirms the adapter is really gone, so the next connect can reuse the
  /// name "Voidrau" instead of being handed "Voidrau 2" by Windows.
  Future<void> _awaitAdapterGone() async {
    final name = tunAdapter.isEmpty ? adapterBase : tunAdapter;
    tunAdapter = '';
    tunIndex = -1;
    for (var i = 0; i < 8; i++) {
      final rows = await _interfaces();
      if (Netsh.findAdapter(rows, name) == null) return;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    _logLine('WinTUN adapter "$name" is still registered after the bridge exited');
  }

  /// Removes orphaned WinTUN adapters left by hard-killed runs (crash,
  /// force-close, older builds) so the next bridge reuses the clean name
  /// "Voidrau" instead of landing on "Voidrau 2" — and so a stale
  /// adapter stops showing up in the tray as "No Internet access".
  /// Only our own adapter names are ever matched (see [WinTunCleanup]).
  /// Never throws: a sweep failure is logged and the connect continues
  /// with whatever adapter Windows hands the bridge.
  Future<void> _sweepStaleAdapters() async {
    final stale = WinTunCleanup.staleAdapters(
      await _interfaces(),
      bases: [adapterBase, ...legacyAdapterBases],
      keepIndex: tunIndex >= 0 ? tunIndex : null,
    );
    if (stale.isEmpty) return;
    _logLine('removing ${stale.length} stale WinTUN adapter(s): '
        '${stale.map((a) => '${a.name} (#${a.index})').join(', ')}');
    // Resolve instance IDs first: `pnputil /remove-device` needs them,
    // and a name alone cannot address a device. Get-NetAdapter exists
    // since Windows 8; on a machine where it fails, fall back to
    // disabling by index (the previous behaviour).
    final Map<String, String> ids = {};
    try {
      final r = await Process.run(
        'powershell',
        ['-NoProfile', '-Command', WinTunCleanup.pnpListScript()],
      );
      if (r.exitCode == 0) {
        for (final d in WinTunCleanup.parsePnpDevices('${r.stdout}')) {
          ids[d.name.toLowerCase()] = d.instanceId;
        }
      }
    } catch (e) {
      AppLog.report('engine.pnpDevices', e);
    }
    for (final a in stale) {
      final id = ids[a.name.toLowerCase()];
      if (id != null) {
        final removed = await Process.run('pnputil',
            WinTunCleanup.removeDeviceArgs(id));
        if (removed.exitCode == 0) {
          _logLine('removed stale adapter ${a.name} (#${a.index})');
          continue;
        }
        _logLine('pnputil /remove-device ${a.name} failed '
            '(${removed.exitCode}) — disabling instead');
      }
      await Process.run('netsh',
          ['interface', 'set', 'interface', '${a.index}', 'admin=disable']);
    }
    // Wait for the names to actually disappear (up to ~10 s) before the
    // bridge starts — a removal that has not landed yet still hands the
    // bridge a numbered name. The old 2.4 s wait was not enough for a
    // device removal to settle.
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      final remaining = WinTunCleanup.staleAdapters(
        await _interfaces(),
        bases: [adapterBase, ...legacyAdapterBases],
        keepIndex: tunIndex >= 0 ? tunIndex : null,
      );
      if (remaining.isEmpty) return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    _logLine('stale WinTUN adapter(s) still registered after the sweep');
  }

  /// Clears the DNS cache so a negative entry cached *before* the tunnel
  /// came up ("could not find host" from the broken mapdns era) cannot
  /// keep failing lookups after the fix. Best effort, never throws.
  Future<void> _flushDns() async {
    try {
      await Process.run('ipconfig', ['/flushdns']);
    } catch (e) {
      AppLog.report('engine.flushDns', e);
    }
  }

  Future<List<NetInterface>> _interfaces() async {
    try {
      final r = await Process.run(
          'netsh', ['interface', 'ipv4', 'show', 'interfaces']);
      return Netsh.parseInterfaces('${r.stdout}');
    } catch (_) {
      return const [];
    }
  }

  Future<void> recover() async {
    await stop();
    await _flushDns();
    // A run that was hard-killed can leave the adapter registered. The
    // sweep removes it (disabling alone does not free the name, which is
    // why "Voidrau 2/4/6" accumulated).
    await _sweepStaleAdapters();
  }

  bool _coreExited = false;

  /// Waits for the SOCKS5 listener to answer a real method-selection
  /// greeting, failing fast when the core exits (bad flags, unwritable
  /// identity path, no route) instead of hanging the whole budget.
  Future<bool> _waitSocks(Duration budget, {int? stopGen}) async {
    final deadline = DateTime.now().add(budget);
    while (DateTime.now().isBefore(deadline)) {
      if (_core == null || _coreExited) return false;
      if (stopGen != null && stopGen != _stopGeneration) return false;
      final ok = await SocksProbe.handshake(
          port: _socksPort, timeout: const Duration(seconds: 2));
      if (ok) return true;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    return false;
  }

  void _onLog(String chunk) {
    for (final line in chunk.split(RegExp(r'\r?\n'))) {
      if (line.trim().isEmpty) continue;
      _logs.add(line);
      final ip = _extractIp(line);
      if (ip != null) {
        endpoint = ip;
        // A gateway/endpoint discovered after the bypass routes went in
        // needs its route now, not on the next connect — otherwise the
        // core's own traffic to it loops into the TUN.
        // Except the egress gate's own probe targets: bypassing one of
        // them sends the gate's probe itself out of the physical line,
        // and the gate would read its own measurement as a leak.
        if (SocksProbe.isEgressProbeTargetIp(ip)) {
          _logLine('endpoint $ip is an egress probe target — not bypassed');
        } else if (_bypass.add(ip) && _bypassRoutesInstalled) {
          unawaited(_installBypassRoute(ip));
        }
      }
      final counters = CoreStats.parse(line);
      if (counters != null) {
        downloadBytes = counters.downBytes;
        uploadBytes = counters.upBytes;
      }
      // lastError comes only from the engine's own structured error
      // paths (core exit, missing files, failed capture) — never from
      // a log line that merely contains "error"/"failed"/"refused":
      // a stale transient line used to overwrite the real failure.
      final lower = line.toLowerCase();
      if (lower.contains('scan') ||
          lower.contains('hunting') ||
          lower.contains('identity ready')) {
        // Never demote an error state: a buffered "scan" line after a core
        // exit must not hide the failure (endless-spinner regression).
        if (phase != EnginePhase.connected && phase != EnginePhase.error) {
          phase = EnginePhase.scanning;
        }
      }
      if (lower.contains('reconnect')) {
        // Guarded like the other transitions: any log line merely *containing*
        // the word must not demote a fully connected (or failed) tunnel.
        if (phase != EnginePhase.connected && phase != EnginePhase.error) {
          phase = EnginePhase.reconnecting;
        }
      }
      if (lower.contains('validated') || lower.contains('handshake')) {
        if (phase != EnginePhase.connected && phase != EnginePhase.error) {
          phase = EnginePhase.connecting;
        }
      }
      _emit();
    }
  }

  /// The endpoint IP out of a core log line, or null. Phase 3.4: only
  /// the core's structured `AETHER_ENDPOINT=<ip>[:port]` line counts.
  /// The old heuristic (any line mentioning peer/endpoint/gateway/
  /// connected/using plus a dotted quad) let remote-influenced strings
  /// — Tor relay banners, Psiphon server entries — install physical
  /// /32 bypass routes for attacker-chosen IPs. Configured endpoints
  /// (settings.endpoint, WARP endpoints, the resolved Worker domain)
  /// are added separately in [_bypassUpstreams]/[_resolveBypassIps];
  /// nothing else may create a bypass. Pure, for unit tests.
  static String? extractEndpointIp(String line) {
    final m = RegExp(r'AETHER_ENDPOINT=(\d{1,3}(?:\.\d{1,3}){3})(?::\d+)?')
        .firstMatch(line);
    if (m == null) return null;
    final ip = m.group(1)!;
    if (ip.split('.').any((o) => int.parse(o) > 255)) return null;
    if (ip.startsWith('127.') || ip.startsWith('198.18.') || ip == '0.0.0.0') {
      return null;
    }
    return ip;
  }

  String? _extractIp(String line) => extractEndpointIp(line);

  Future<void> _captureGateway() async {
    final r = await Process.run('route', ['print']);
    // Never capture our own tunnel address: after a crash the default route can
    // still point at 198.18.0.1, and "bypass the upstream through that" is a
    // routing loop with no way out.
    final gw = Netsh.parseGateway('${r.stdout}', ignore: tunIp);
    if (gw != null) _originalGw = gw;
  }

  /// Brings up the WinTUN device: pick a bridge that can actually run on this
  /// Windows, wait for the adapter, then configure address, DNS and routes.
  ///
  /// The old version hard-coded one bridge (`tun2socks.exe`) and one failure
  /// sentence ("WinTUN adapter never appeared"). That message hid the two
  /// reasons it really happens: the bridge process died on the spot (a Go
  /// build that needs Windows 10+, or a GOAMD64=v3 build that needs an AVX2
  /// CPU), or Windows registered the adapter under a different name. Both are
  /// now detected, reported and — where possible — retried with another bridge.
  Future<bool> _startTun(String dir, VpnSettings settings) async {
    final win = await windowsBuild();
    await _captureGateway();
    tunBackend = '';
    tunAdapter = '';
    tunIndex = -1;
    tunError = '';
    egressState = '—';
    // Orphaned adapters from hard-killed runs (field case: "Voidrau 6"
    // while Diagnostics showed #41) must go *before* any bridge starts,
    // so the bridge that starts next reuses the clean name "Voidrau"
    // instead of landing on "Voidrau 7".
    await _sweepStaleAdapters();

    // The installed layout keeps every bridge next to `voidrauvpn.exe`; a
    // development run keeps them in `third_party/windows`.
    final dirs = <String>[
      dir,
      p.join(Directory.current.path, 'third_party', 'windows'),
    ];
    File? find(String name) {
      for (final d in dirs) {
        final f = File(p.join(d, name));
        if (f.existsSync()) return f;
      }
      return null;
    }

    final wintun = find('wintun.dll');
    final bridges = <TunBackend, File>{
      for (final b in TunBackend.values)
        if (find(b.fileName) != null) b: find(b.fileName)!,
    };
    final missing = <String>[
      if (wintun == null) 'wintun.dll',
      ...TunBackend.values
          .where((b) => !bridges.containsKey(b))
          .map((b) => b.fileName),
    ];
    if (wintun == null || bridges.isEmpty) {
      lastError = 'device VPN files missing (${missing.join(', ')}) — '
          'reinstall VoidrauVPN; running SOCKS5 only';
      tunError = lastError;
      _logLine(lastError);
      return false;
    }
    if (missing.isNotEmpty) {
      _logLine('device VPN: not installed → ${missing.join(', ')}');
    }

    final failures = <TunFailure>[];
    // A chain hop (Psiphon/Tor last) makes the device egress TCP-only:
    // only hev's mapdns can carry DNS there, so hev goes first.
    final chainHop = CoreLaunch.isChainHop(settings);
    for (final backend in TunPlan.order(
        build: win, available: bridges.keys, preferMapDns: chainHop)) {
      _logLine('device VPN: trying ${backend.label} on ${win.label}');
      final attempt =
          await _tryTun(backend, bridges[backend]!, wintun, settings);
      if (attempt.ok) {
        tunBackend = backend.label;
        _logLine(
            'device VPN: $backend.label up on "$tunAdapter" (#$tunIndex)');
        return true;
      }
      failures.add(TunFailure(backend, attempt.reason));
      _logLine('device VPN: ${backend.label} failed — ${attempt.reason}');
      await _removeRoutes();
      await _killTun();
      await _awaitAdapterGone();
      // A netsh/route refusal is not this bridge's fault: no other bridge will
      // get past it either, so stop instead of burning another 20 s.
      if (attempt.fatal) break;
    }

    final why = failures.map((f) => '$f').join(' | ');
    lastError = 'device VPN unavailable (${win.label}) — $why';
    tunError = lastError;
    return false;
  }

  Future<_TunAttempt> _tryTun(
    TunBackend backend,
    File exe,
    File wintun,
    VpnSettings settings,
  ) async {
    _tunTail.clear();
    _tunExit = null;

    // Every bridge loads wintun.dll from its own directory, and the MSYS build
    // of hev also needs msys-2.0.dll there. Fail fast with a reason the user
    // can act on instead of waiting 20 s for an adapter that cannot appear.
    final here = exe.parent.path;
    final localWintun = File(p.join(here, 'wintun.dll'));
    if (!localWintun.existsSync()) {
      try {
        wintun.copySync(localWintun.path);
      } catch (e) {
        return _TunAttempt.fail('wintun.dll is not next to ${exe.path}: $e');
      }
    }
    if (backend == TunBackend.hev &&
        !File(p.join(here, 'msys-2.0.dll')).existsSync()) {
      return _TunAttempt.fail(
          'msys-2.0.dll is missing next to ${exe.path} (MSYS runtime)');
    }

    final List<String> args;
    if (backend == TunBackend.hev) {
      // hev is configured by a YAML file. It creates the WinTUN adapter named
      // below and sets the MTU; address, DNS and routes stay ours so that both
      // bridges are configured identically.
      final cfg = File(p.join(runtimeDir, 'hev.yml'));
      try {
        await cfg.writeAsString(HevConfig.yaml(
          adapterName: adapterBase,
          mtu: settings.deviceMtu,
          socksPort: _devicePort,
          ipv6: settings.ipv6Tunnel,
          // Never mapdns on Windows: its fake-IP answers (240.0.0.0/4)
          // break the Windows resolver — field case 2026-12-08, the
          // tunnel reported "verified" while no site opened. The adapter
          // gets real DNS (1.1.1.1 / 1.0.0.1) in [_configureAdapter]
          // instead, in chain mode too. The builder still *can* emit a
          // mapdns block (Android uses it); Windows just never asks for
          // one any more.
          mapDns: false,
          logLevel: settings.logLevel,
          fast: settings.perfToken == 'high',
        ));
      } catch (e) {
        return _TunAttempt.fail('cannot write ${cfg.path}: $e');
      }
      args = [cfg.path];
    } else {
      args = [
        '-device',
        'tun://$adapterBase',
        '-proxy',
        'socks5://127.0.0.1:$_devicePort',
        '-loglevel',
        'info',
      ];
      // The Go bridge's gVisor stack keeps a fixed, small TCP window unless it
      // is told otherwise, and a fixed window divided by the round trip is the
      // ceiling on every download. Auto-tuning lets the stack grow the window
      // while the connection can use it and keeps memory small when it cannot —
      // a floor *and* a ceiling fix, for one flag.
      if (settings.perfToken == 'high') {
        args.addAll([
          // Receive windows grow with what the connection can use...
          '-tcp-auto-tuning=true',
          // ...and the send buffer (uploads) starts at 1 MiB instead of the
          // netstack default, which is what a high round trip makes small.
          '-tcp-sndbuf=1MiB',
        ]);
      }
    }

    try {
      _tun = await Process.start(exe.path, args, workingDirectory: here);
    } catch (e) {
      return _TunAttempt.fail('cannot start ${exe.path}: $e');
    }
    final proc = _tun!;
    proc.stdout.transform(utf8.decoder).listen(_onTunLog);
    proc.stderr.transform(utf8.decoder).listen(_onTunLog);
    unawaited(proc.exitCode.then((code) {
      // Only this attempt's process may report an exit code: a bridge that is
      // still shutting down from the previous attempt would otherwise make the
      // next one look like it died on the spot.
      if (identical(_tun, proc)) _tunExit = code;
      _onTunLog('${backend.fileName} exited ($code)');
      // A bridge that dies under a live session takes the adapter (and
      // its routes) with it — the machine is direct again. Fail the
      // session loudly and engage the kill switch; the watchdog's
      // reconnect rebuilds capture. Only *this* session's bridge may
      // do that (Phase 4): a previous attempt's bridge finishing its
      // shutdown during a fresh connected session is not a drop.
      if (identical(_tun, proc) &&
          phase == EnginePhase.connected &&
          !_stopping) {
        phase = EnginePhase.error;
        message = 'TUN bridge exited ($code)';
        _emit();
        unawaited(engageKillSwitch());
      }
    }));

    // Wait for the WinTUN adapter to materialise; do not assume 2 seconds, and
    // stop waiting the moment the bridge dies so the real reason survives.
    NetInterface? adapter;
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      adapter = Netsh.findAdapter(await _interfaces(), adapterBase);
      if (adapter != null) break;
      final exit = _tunExit;
      if (exit != null) return _TunAttempt.fail(_exitReason(exit));
    }
    if (adapter == null) {
      final exit = _tunExit;
      if (exit != null) return _TunAttempt.fail(_exitReason(exit));
      final tail = _tunTail.isEmpty ? 'no output' : _tunTail.last;
      return _TunAttempt.fail(
          'WinTUN adapter "$adapterBase" never appeared within 20 s (bridge still running, last: $tail)');
    }
    tunAdapter = adapter.name;
    tunIndex = adapter.index;

    // Chain hops used to get their DNS from HEV mapdns; that is gone
    // (see the `mapDns: false` above) — DNS now rides the adapter's real
    // resolvers in every mode, and the DNS check in [_capture] proves it
    // instead of the tunnel silently shipping dead DNS.
    if (CoreLaunch.isChainHop(settings)) {
      _logLine('chain hop in path — DNS via the adapter\'s real resolvers '
          '(mapdns disabled: its fake IPs break the Windows resolver)');
    }

    final cfg = await _configureAdapter(settings);
    if (cfg != null) return cfg;

    // Upstreams must be bypassed *before* the default route goes in.
    if (!await _bypassUpstreams(settings)) {
      return _TunAttempt.fail(
          'no upstream gateway found — the tunnel\'s own upstreams cannot '
          'be bypassed, so installing the default route would send the '
          'core\'s own connection into the TUN',
          fatal: true);
    }
    final route = await _installDefaultRoute();
    if (route != null) {
      return _TunAttempt.fail('default route install failed: $route',
          fatal: true);
    }
    await _bypassLanRoutes();
    await _bypassDirectRoutes(settings);
    final v6 = await _installIpv6Route(settings);
    if (v6 != null) {
      return _TunAttempt.fail('IPv6 route install failed: $v6', fatal: true);
    }
    return _TunAttempt.success();
  }

  /// Address, MTU and DNS on the adapter. Returns null on success, or the
  /// failure to report. Retried briefly: the adapter is listed by netsh a
  /// moment before it accepts configuration.
  Future<_TunAttempt?> _configureAdapter(VpnSettings settings) async {
    ProcessResult? addr;
    for (var i = 0; i < 4; i++) {
      addr = await _netsh([
        'interface', 'ipv4', 'set', 'address',
        'name=@if@',
        'source=static',
        'addr=$tunIp',
        'mask=$tunMask',
      ]);
      if (addr.exitCode == 0) break;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (addr == null || addr.exitCode != 0) {
      return _TunAttempt.fail(
          'netsh set address on "$tunAdapter" failed: ${_out(addr)}',
          fatal: true);
    }

    // Best effort: a wrong MTU costs performance, not connectivity.
    final mtu = await _netsh([
      'interface', 'ipv4', 'set', 'subinterface',
      '@if@',
      'mtu=${settings.deviceMtu}',
      'store=persistent',
    ]);
    if (mtu.exitCode != 0) _logLine('netsh set mtu: ${_out(mtu)}');

    // The adapter's resolvers are always real ones (1.1.1.1 / 1.0.0.1).
    // HEV mapdns used to be the adapter DNS in chain mode, but its
    // fake-IP answers (240.0.0.0/4) break the Windows resolver — field
    // case 2026-12-08: the tunnel reported "verified" while `ping
    // google.com` failed with "could not find host". A manual
    // 1.1.1.1 + flushdns fixed it, so the app now applies that itself
    // on every connect and the fix survives reconnects.
    final dns = await _netsh([
      'interface', 'ipv4', 'set', 'dns', 'name=@if@', 'static',
      '1.1.1.1',
    ]);
    if (dns.exitCode != 0) _logLine('netsh set dns: ${_out(dns)}');
    final dns2 = await _netsh([
      'interface', 'ipv4', 'add', 'dns',
      'name=@if@',
      '1.0.0.1',
      'index=2',
    ]);
    if (dns2.exitCode != 0) _logLine('netsh add dns: ${_out(dns2)}');

    // DNS preference: Windows answers lookups on the adapter with the
    // lowest interface metric, and a WinTUN adapter's automatic metric
    // (from its reported link speed) usually loses to Ethernet/Wi-Fi —
    // so the physical adapter's ISP DNS answers first, and a filtered
    // answer (WSANO_DATA, errno 11004) can break name resolution even
    // while the tunnel itself is fine. Pin the TUN adapter to metric 1
    // so its DNS (1.1.1.1 / 1.0.0.1) is preferred. Best effort only: a
    // failed write is logged, never fatal — the egress probe no longer
    // needs DNS at all.
    final metric = await _netsh([
      'interface', 'ipv4', 'set', 'interface',
      '@if@',
      'metric=1',
    ]);
    if (metric.exitCode != 0) {
      _logLine('netsh set interface metric: ${_out(metric)}');
    } else {
      _logLine('TUN adapter interface metric set to 1 (its DNS preferred)');
    }
    return null;
  }

  /// Sends a netsh sub-command to the tunnel adapter, trying the interface
  /// index first (digits survive Windows command-line quoting) and the real
  /// adapter name second ("Voidrau 2" contains a space).
  Future<ProcessResult> _netsh(List<String> argv) async {
    ProcessResult? last;
    for (final target in ['$tunIndex', tunAdapter]) {
      if (target.isEmpty || target == '-1') continue;
      last = await Process.run(
          'netsh', argv.map((a) => a.replaceAll('@if@', target)).toList());
      if (last.exitCode == 0) return last;
    }
    return last ?? ProcessResult(0, 1, '', 'netsh was not run');
  }

  static String _out(ProcessResult? r) =>
      r == null ? 'no result' : '${r.stdout}${r.stderr}'.trim();

  /// The full routing table as `route print` prints it — the view every
  /// route verification below relies on. The full form works on every build;
  /// the filtered `route print 0.0.0.0` variant is one moving part we do not
  /// need.
  Future<String> _routeTable() async {
    try {
      final r = await Process.run('route', ['print']);
      return '${r.stdout}';
    } catch (_) {
      return '';
    }
  }

  /// True when the machine has a global IPv6 default route (`route
  /// print -6` shows `::/0`). Best effort: a failure to even ask means
  /// "unknown", treated as absent so a tooling hiccup cannot block a
  /// connect on a machine with no IPv6 to leak.
  Future<bool> _detectIpv6Default() async {
    try {
      final r = await Process.run('route', ['print', '-6']);
      return Netsh.hasIpv6DefaultRoute('${r.stdout}');
    } catch (_) {
      return false;
    }
  }

  /// Captures IPv6 for TUN mode: an on-link `::/0` via the TUN adapter.
  ///
  /// With the IPv6 tunnel setting on, the adapter also gets the `fc00::1`
  /// address the bridge config already names (hev stamps it itself; for
  /// tun2socks netsh does it here, best effort). With the setting off,
  /// the route still goes in — into a bridge with no IPv6 egress — so
  /// IPv6 fails closed inside the tunnel instead of leaking direct while
  /// the UI claims a full device VPN. Returns null on success (or when
  /// there is no IPv6 default to capture), or the failure to report.
  Future<String?> _installIpv6Route(VpnSettings settings) async {
    if (!_hasIpv6Default) return null;
    if (settings.ipv6Tunnel) {
      try {
        await Process.run('netsh', [
          'interface', 'ipv6', 'set', 'address',
          'interface=$tunIndex', 'address=fc00::1',
        ]);
      } catch (e) {
        AppLog.report('engine.netshIpv6Address', e);
      }
    }
    try {
      final r = await Process.run('netsh', [
        'interface', 'ipv6', 'add', 'route',
        'prefix=::/0', 'interface=$tunIndex', 'metric=5',
      ]);
      if (r.exitCode != 0) return _out(r);
    } catch (e) {
      return '$e';
    }
    _ipv6RouteInstalled = true;
    _logLine(settings.ipv6Tunnel
        ? 'IPv6 default route → TUN (IPv6 tunnel on)'
        : 'IPv6 default route → TUN (blocked: IPv6 tunnel off, fail closed)');
    return null;
  }

  /// One-line summary of whatever default routes the table currently holds — what
  /// gets appended to a failed install so the next "not in the table" is
  /// diagnosable from the log instead of invisible. Pure (parses via
  /// [Netsh.parseRouteLines]), so the summary is unit-testable.
  static String defaultRouteSnapshot(String table) {
    final defaults = Netsh.parseRouteLines(table)
        .where((l) => l.destination == '0.0.0.0' && l.mask == '0.0.0.0')
        .map((l) => '${l.gateway}→${l.interfaceAddress} (m${l.metric})')
        .toList();
    return defaults.isEmpty ? 'no default route at all' : defaults.join(', ');
  }

  String _defaultRouteSnapshot(String table) => defaultRouteSnapshot(table);

  /// Installs the default route through the tunnel.
  ///
  /// The accepted form differs per bridge and per Windows: with a /30 on the
  /// adapter the tunnel IP is a valid on-link next hop, while an on-link route
  /// pinned to the interface index (`if <idx>`, gateway 0.0.0.0) is what the
  /// hev bridge documents. Try them in order and remember the winner so
  /// disconnect can remove exactly that route — `route delete 0.0.0.0` without
  /// a next hop would delete the machine's own default route too.
  ///
  /// The verification must not assume the route is printed the way it was
  /// requested: Windows normalizes a gateway that is the adapter's *own*
  /// address into an on-link route, whose Gateway column is a localized word
  /// ("On-link") instead of an IP. A check that only matches IPs reports a
  /// successfully installed route as "not in the table" — which is exactly
  /// how a working Windows 8.1 tunnel turned into "device VPN unavailable".
  Future<String?> _installDefaultRoute() async {
    final attempts = <String>[];
    final candidates = <_RouteForm>[
      _RouteForm(
        ['route', 'add', '0.0.0.0', 'mask', '0.0.0.0', tunIp, 'metric', '5', 'if', '$tunIndex'],
        ['route', 'delete', '0.0.0.0', 'mask', '0.0.0.0', tunIp, 'if', '$tunIndex'],
      ),
      _RouteForm(
        ['route', 'add', '0.0.0.0', 'mask', '0.0.0.0', '0.0.0.0', 'metric', '5', 'if', '$tunIndex'],
        ['route', 'delete', '0.0.0.0', 'mask', '0.0.0.0', '0.0.0.0', 'if', '$tunIndex'],
      ),
      const _RouteForm(
        ['route', 'add', '0.0.0.0', 'mask', '0.0.0.0', tunIp, 'metric', '5'],
        ['route', 'delete', '0.0.0.0', 'mask', '0.0.0.0', tunIp],
      ),
      _RouteForm(
        ['netsh', 'interface', 'ipv4', 'add', 'route', 'prefix=0.0.0.0/0', 'interface=$tunIndex', 'nexthop=$tunIp', 'metric=5'],
        ['netsh', 'interface', 'ipv4', 'delete', 'route', 'prefix=0.0.0.0/0', 'interface=$tunIndex'],
      ),
      _RouteForm(
        ['netsh', 'interface', 'ipv4', 'add', 'route', 'prefix=0.0.0.0/0', 'interface=$tunIndex'],
        ['netsh', 'interface', 'ipv4', 'delete', 'route', 'prefix=0.0.0.0/0', 'interface=$tunIndex'],
      ),
      // Some netsh builds resolve the interface by name where the index
      // comes up short (and a name still resolves when the adapter was
      // handed out as "Voidrau 2" — its index is exactly what we have).
      if (tunAdapter.isNotEmpty) ...[
        _RouteForm(
          ['netsh', 'interface', 'ipv4', 'add', 'route', 'prefix=0.0.0.0/0', 'interface=$tunAdapter', 'nexthop=$tunIp', 'metric=5'],
          ['netsh', 'interface', 'ipv4', 'delete', 'route', 'prefix=0.0.0.0/0', 'interface=$tunAdapter'],
        ),
        _RouteForm(
          ['netsh', 'interface', 'ipv4', 'add', 'route', 'prefix=0.0.0.0/0', 'interface=$tunAdapter'],
          ['netsh', 'interface', 'ipv4', 'delete', 'route', 'prefix=0.0.0.0/0', 'interface=$tunAdapter'],
        ),
      ],
    ];

    for (final form in candidates) {
      if (form.add.contains('-1')) continue; // no interface index known
      final r = await Process.run(form.add.first, form.add.sublist(1));
      if (r.exitCode == 0) {
        _logLine('default route: ${form.add.join(' ')}');
        // Trust but verify — against the full table, the way a human would:
        // some Windows builds publish the route under an on-link spelling
        // (Gateway column shows a localized word, not an IP) and the
        // verification used to be blind to that.
        final check = await _routeTable();
        if (Netsh.hasDefaultRoute(check, tunIp)) {
          _defaultRouteDelete = form.delete;
          return null;
        }
        // The command was accepted yet nothing is in the table: undo it
        // before trying the next form so we never end up with two default
        // routes through the tunnel.
        await Process.run(form.delete.first, form.delete.sublist(1));
        attempts.add('${form.add.join(' ')} → accepted but not in the table');
        continue;
      }
      attempts.add('${form.add.join(' ')} → ${_out(r)}');
    }
    final snapshot =
        _defaultRouteSnapshot(await _routeTable());
    return attempts.isEmpty
        ? 'no route command was tried'
        : '${attempts.join(' || ')} [table: $snapshot]';
  }

  Future<void> _bypassLanRoutes() async {
    final gw = _originalGw;
    if (!_bypassLan || gw == null) return;
    const lan = [
      ['10.0.0.0', '255.0.0.0'],
      ['172.16.0.0', '255.240.0.0'],
      ['192.168.0.0', '255.255.0.0'],
    ];
    for (final row in lan) {
      final r = await Process.run('route', ['add', row[0], 'mask', row[1], gw]);
      if (r.exitCode != 0) {
        // A failed add must not be recorded as bypassed: LAN traffic to
        // this range would silently go through the tunnel instead.
        _logLine('warning: LAN bypass route ${row[0]} failed: ${_out(r)} — '
            'LAN traffic to ${row[0]} will go through the tunnel');
        continue;
      }
      _lanBypass.add(row[0]);
    }
  }

  /// Installs the routes that make the "direct" split rules work on Windows.
  ///
  /// A rule alone changes nothing there: the core's own socket still leaves
  /// through the adapter, which hands the packet back to the core. Only an
  /// address-level rule can be honoured, and only because the routing table can
  /// be told to send that network out of the physical gateway instead — the same
  /// mechanism the LAN bypass uses. Name-based rules stay Android-only on
  /// purpose (see [SplitRules.coreDirectEntries]).
  ///
  /// User rules are installed as written, even when one covers an egress
  /// probe target: that is the user's explicit routing choice, and the
  /// gate handles it at measurement time instead (a reading taken via a
  /// bypassed target is invalid, never a leak — see
  /// [_confirmEgressLeak]).
  Future<void> _bypassDirectRoutes(VpnSettings settings) async {
    final gw = _originalGw;
    final routes = SplitRules.windowsBypassRoutes(settings);
    if (routes.isEmpty || gw == null) return;
    for (final row in routes) {
      if (_lanBypass.contains(row[0])) continue;
      final r =
          await Process.run('route', ['add', row[0], 'mask', row[1], gw]);
      if (r.exitCode != 0) {
        _logLine('warning: split-tunnel bypass route ${row[0]} failed: '
            '${_out(r)} — traffic to ${row[0]} will go through the tunnel');
        continue;
      }
      _lanBypass.add(row[0]);
      _logLine('split tunneling: ${row[0]}/${row[1]} bypasses the tunnel');
    }
  }

  /// Deletes the default route through the tunnel and *proves it is gone*.
  ///
  /// The form-specific delete can miss how Windows actually stored the route:
  /// a route requested with the tunnel address as gateway is stored (and
  /// printed) as an on-link route, whose Gateway column shows the localized
  /// "On-link" word — `route delete 0.0.0.0 mask 0.0.0.0 198.18.0.1` does not
  /// match it, just as a delete that names 0.0.0.0 does not match a stored
  /// gateway. Left behind, such a route points the machine's only default at
  /// a dead tunnel, so every spelling is tried until the table is clean.
  /// None of them can touch the user's real default route: they all name
  /// either our tunnel address or our adapter.
  Future<void> _removeTunDefaultRoute() async {
    final del = _defaultRouteDelete;
    _defaultRouteDelete = null;
    if (del != null) {
      final r = await Process.run(del.first, del.sublist(1));
      if (r.exitCode != 0) _logLine('default route delete: ${_out(r)}');
    }
    // A crashed run may leave a route behind with no remembered delete, and
    // the index is only known once the adapter is still around to ask for.
    if (tunIndex < 0) {
      final adapter = Netsh.findAdapter(await _interfaces(), adapterBase);
      if (adapter != null) tunIndex = adapter.index;
    }
    for (var pass = 0; pass < 3; pass++) {
      if (!Netsh.hasDefaultRoute(await _routeTable(), tunIp)) return;
      final trys = <List<String>>[
        if (tunIndex >= 0)
          ['route', 'delete', '0.0.0.0', 'mask', '0.0.0.0', '0.0.0.0', 'if', '$tunIndex'],
        ['route', 'delete', '0.0.0.0', 'mask', '0.0.0.0', tunIp],
        if (tunIndex >= 0)
          ['netsh', 'interface', 'ipv4', 'delete', 'route', 'prefix=0.0.0.0/0', 'interface=$tunIndex'],
        if (tunAdapter.isNotEmpty)
          ['netsh', 'interface', 'ipv4', 'delete', 'route', 'prefix=0.0.0.0/0', 'interface=$tunAdapter'],
      ];
      var removed = false;
      for (final t in trys) {
        final r = await Process.run(t.first, t.sublist(1));
        if (r.exitCode == 0) removed = true;
      }
      if (!removed) {
        _logLine('default route through the tunnel survives deletion — '
            'the adapter teardown will drop it');
        return;
      }
    }
    _logLine('default route through the tunnel still in the table after '
        'cleanup — the adapter teardown will drop it');
  }

  /// Removes everything this session added to the routing table.
  ///
  /// [forgetUpstreams] is only true on a real disconnect. Between two bridge
  /// attempts the upstream addresses stay known: re-adding the default route
  /// without the matching bypass routes would send the core's own connection
  /// into the tunnel — a routing loop, not a VPN.
  Future<void> _removeRoutes({bool forgetUpstreams = false}) async {
    if (_ipv6RouteInstalled) {
      _ipv6RouteInstalled = false;
      if (tunIndex >= 0) {
        try {
          await Process.run('netsh', [
            'interface', 'ipv6', 'delete', 'route',
            'prefix=::/0', 'interface=$tunIndex',
          ]);
        } catch (e) {
          AppLog.report('engine.netshIpv6Route', e);
        }
      }
    }
    await _removeTunDefaultRoute();
    for (final dest in _rangeRoutes) {
      await Process.run('route', ['delete', dest]);
    }
    if (_originalGw != null) {
      for (final ip in _bypass) {
        await Process.run('route', ['delete', ip]);
      }
    }
    for (final ip in _lanBypass) {
      await Process.run('route', ['delete', ip]);
    }
    if (forgetUpstreams) _bypass.clear();
    _bypassRoutesInstalled = false;
    _lanBypass.clear();
    _rangeRoutes.clear();
  }

  /// Bypass the tunnel's own upstreams before the default route goes in —
  /// missing one is the difference between a tunnel and a routing loop. The
  /// ranges are the full WARP candidate space the core can scan
  /// (the core's connectivity prober), collapsed into the documented /20
  /// ingress blocks.
  ///
  /// Returns false when no upstream gateway exists: without one the
  /// core's own connection has no bypass route, so the caller must abort
  /// the TUN attempt instead of installing a default route that loops
  /// the core's traffic into the tunnel. There is no legitimate
  /// no-gateway case — a machine that can dial a tunnel has a default
  /// gateway, and a failed attempt falls back to the verified system
  /// proxy instead of leaving the user offline.
  Future<bool> _bypassUpstreams(VpnSettings settings) async {
    const warpRanges = [
      ['162.159.192.0', '255.255.240.0'], // 162.159.192-207, every MASQUE CIDR
      ['188.114.96.0', '255.255.240.0'], // 188.114.96-111
      ['162.159.36.0', '255.255.255.0'],
      ['162.159.46.0', '255.255.255.0'],
    ];
    final custom = settings.endpoint.trim();
    if (custom.isNotEmpty) {
      final ip = RegExp(r'(\d{1,3}(?:\.\d{1,3}){3})').firstMatch(custom);
      if (ip != null) _bypass.add(ip.group(1)!);
    }
    // Xray path: the worker/WARP upstreams resolved at capture time.
    _bypass.addAll(_extraBypassIps);
    final gw = _originalGw;
    if (gw == null) {
      _logLine('no upstream gateway found — aborting the TUN attempt '
          '(upstreams cannot be bypassed)');
      return false;
    }
    // Copy: log lines arriving mid-loop add to _bypass, and iterating
    // the live set would throw.
    for (final ip in _bypass.toList()) {
      // Probe targets are never bypassed (see [_installBypassRoute]).
      if (SocksProbe.isEgressProbeTargetIp(ip)) {
        _logLine('not bypassing $ip — it is an egress probe target');
        continue;
      }
      await Process.run(
          'route', ['add', ip, 'mask', '255.255.255.255', gw]);
    }
    _rangeRoutes.clear();
    // Phase 3.4 narrowing: the broad WARP candidate ranges exist only
    // because the Aether core scans MASQUE/WireGuard gateways inside
    // them and may re-dial a different address after the TUN is up.
    // They are therefore installed only for those protocols and only
    // when no exact endpoint is configured (a configured endpoint
    // already got its /32 above). Xray Worker/WARP upstreams are exact
    // IPs from _resolveBypassIps, and Psiphon/Tor hops never dial
    // these ranges — bypassing them there only leaked unrelated
    // Cloudflare-hosted traffic direct.
    final warpFamily = settings.protocol == Protocol.masque ||
        settings.protocol == Protocol.wg ||
        settings.protocol == Protocol.gool ||
        settings.protocol == Protocol.mim ||
        settings.protocol == Protocol.smart;
    if (warpFamily && custom.isEmpty && _extraBypassIps.isEmpty) {
      for (final row in warpRanges) {
        await Process.run('route', ['add', row[0], 'mask', row[1], gw]);
        _rangeRoutes.add(row[0]);
      }
    }
    _bypassRoutesInstalled = true;
    return true;
  }

  /// Installs the bypass route for one endpoint IP discovered after the
  /// bypass routes were installed (see [_onLog]): the core's own traffic
  /// to it must leave through the physical gateway, not the TUN.
  Future<void> _installBypassRoute(String ip) async {
    // The egress gate measures the device path with these addresses: a
    // bypass for one of them would send the probe itself direct, and
    // the gate would read its own measurement as a leak. Probe targets
    // are never upstreams — they are the ruler, not the road.
    if (SocksProbe.isEgressProbeTargetIp(ip)) {
      _logLine('not bypassing $ip — it is an egress probe target');
      return;
    }
    final gw = _originalGw;
    if (gw == null) return;
    final r = await Process.run(
        'route', ['add', ip, 'mask', '255.255.255.255', gw]);
    if (r.exitCode != 0) {
      _logLine('warning: bypass route for $ip failed: ${_out(r)} — the '
          'core\'s traffic to $ip may loop into the TUN');
    }
  }

  void _onTunLog(String chunk) {
    for (final line in chunk.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty) continue;
      _tunTail.add(t);
      if (_tunTail.length > 6) _tunTail.removeAt(0);
      _onLog(t);
    }
  }

  /// Turns a bridge's exit status into something a person can act on.
  String _exitReason(int code) {
    final unsigned = ExitCodes.normalize(code);
    final hint = ExitCodes.describe(unsigned);
    final tail = _tunTail.where((l) => !l.contains('exited (')).toList();
    final buf = StringBuffer('exited 0x${unsigned.toRadixString(16)}');
    if (hint != null) buf.write(' — $hint');
    if (tail.isNotEmpty) buf.write(' [${tail.last}]');
    return buf.toString();
  }

  void _logLine(String line) => _logs.add(line);

  void _emit() {
    // Phase 4: this used to be empty ("status is polled"), so a core
    // death left the UI showing "connected" until the controller's
    // next poll — up to the stats/watchdog cadence. Publish the
    // status the moment it changes; the controller subscribes via
    // PlatformEngine.events() at boot. Deduped on the visible fields
    // because _onLog emits per log line.
    if (!_status.hasListener) return;
    final signature = '${phase.name}|$message|$endpoint|$protocol';
    if (signature == _lastEmitted) return;
    _lastEmitted = signature;
    _status.add({'type': 'status', ...statusMap()});
  }
}

/// One command pair: how the default route was installed, and how to undo
/// exactly that.
class _RouteForm {
  const _RouteForm(this.add, this.delete);
  final List<String> add;
  final List<String> delete;
}

/// Outcome of one TUN bridge attempt. [fatal] means the failure is not the
/// bridge's fault (netsh/route refused), so another bridge cannot help.
class _TunAttempt {
  const _TunAttempt(this.ok, this.reason, {this.fatal = false});

  factory _TunAttempt.success() => const _TunAttempt(true, '');
  factory _TunAttempt.fail(String reason, {bool fatal = false}) =>
      _TunAttempt(false, reason, fatal: fatal);

  final bool ok;
  final String reason;
  final bool fatal;
}
