import 'dart:io' show Platform;

import '../models/settings.dart';
import 'split.dart';

/// Builds the tunnel-core launch configuration.
///
/// The core is driven **only through environment variables** and never through
/// CLI flags; that is its documented configuration contract, and env-only
/// keeps the Android and Windows launchers behaviourally identical.
///
/// The list below tracks Aether 2.3.0 (legacy Android build) and 2.5.0
/// (Android 10+ / Windows builds). Every name used here was verified
/// against the pinned 2.5.0 binary itself — its `aether --help` env table
/// and its strings — never guessed from the flag names: in particular
/// `AETHER_HANDSHAKE_VIA` (`--handshake-via`), `AETHER_NAT64` (`--nat64`),
/// `AETHER_OPENER` (`--opener`), `AETHER_MASQUE_SNI` (`--masque-sni`,
/// comma list) and `AETHER_UPSTREAM` (`--upstream`, a proxy URL; tor
/// takes a socks5 address only). `AETHER_INSECURE` exists in 2.5.0 and is
/// deliberately NEVER set: Zero Trust sign-in and bridge downloads are
/// certificate-checked now and stay that way. `AETHER_PROTOCOL` never
/// carries `warp` — since 2.5.0 that token means WireGuard; the enum
/// here sends masque/wg/gool/mim only (pinned by a unit test).
///
/// That is a statement about the *names*. What the 2.5.0 binary *bundles*
/// is verified too, not assumed: the Android arm64 and Windows archives
/// still ship `pt/psiphon-tunnel-core(.exe)` and `pt/lyrebird(.exe)`
/// (hash-checked against the official SHA256SUMS.txt), and the launchers
/// point at them explicitly (`AETHER_PSIPHON_BIN` / `AETHER_TOR_PT`) —
/// 2.5.0 no longer loads psiphon-tunnel-core from the current folder, so
/// no path here may rely on the working directory.
///
/// The one thing the names cannot do on their own is conjure the helper
/// binaries: Psiphon needs `psiphon-tunnel-core` and Tor's bridges need
/// `lyrebird`, and neither ships inside the `aether` binary itself. The app
/// must stage them beside the core (`scripts/fetch_cores.sh`) and point the
/// core at them (`AETHER_PSIPHON_BIN` / `AETHER_TOR_PT`, set by the native
/// launchers) — without them Psiphon dies at startup and Tor only ever
/// sees plain bridges. That staging is what [standaloneHopVerified] now
/// stands for, alongside the core version.
/// transports, the QUIC v2 opener, ECH, the exit lock, traffic counters, the
/// performance profile, the Psiphon/Tor chains and the routing rules.
class CoreLaunch {
  /// Injected by the release workflow (`--dart-define=VOIDRAU_AETHER_VERSION=...`):
  /// v2.3.0 for the legacy Android build, v2.5.0 otherwise. The workflow
  /// passes the tag form (`v2.5.0`); parsers here strip the leading `v`.
  static const coreVersion =
      String.fromEnvironment('VOIDRAU_AETHER_VERSION', defaultValue: '2.5.0');

  /// True when [version] (`2.5.0` or `v2.5.0`) is at least
  /// [major].[minor]. Unparseable versions are NOT at least anything —
  /// fail closed.
  static bool coreAtLeast(String version, int major, int minor) {
    final m = RegExp(r'^v?(\d+)\.(\d+)').firstMatch(version.trim());
    if (m == null) return false;
    final a = int.parse(m.group(1)!), b = int.parse(m.group(2)!);
    return a > major || (a == major && b >= minor);
  }

  /// A listen address the 2.5.0 core will accept, or null. Since 2.5.0 a
  /// wrong `--bind` is a hard error (it was tolerated before), so every
  /// bind this file emits is validated first: IPv4, bracketed IPv6 or a
  /// hostname, plus a port in 1–65535.
  static String? validBind(String raw) {
    final v = raw.trim();
    final m = RegExp(r'^(\[[0-9a-fA-F:]+\]|[^:\s]+):(\d{1,5})$')
        .firstMatch(v);
    if (m == null) return null;
    final host = m.group(1)!;
    final port = int.parse(m.group(2)!);
    if (port < 1 || port > 65535) return null;
    if (!host.startsWith('[')) {
      final ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$')
          .firstMatch(host);
      if (ipv4 != null) {
        for (var i = 1; i <= 4; i++) {
          if (int.parse(ipv4.group(i)!) > 255) return null;
        }
      } else if (!RegExp(
              r'^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)*$')
          .hasMatch(host)) {
        return null;
      }
    }
    return v;
  }

  /// [raw] when it is a bind the core accepts, else [fallback] — a bad
  /// persisted port must degrade to the default listener, never kill the
  /// core at startup with an opaque bind error.
  static String sanitizeBind(String raw,
          {String fallback = '127.0.0.1:1819'}) =>
      validBind(raw) ?? fallback;

  /// The bind values in [settings] that will be replaced by a safe
  /// default at launch (empty when all are well-formed), so the caller
  /// can warn the user in their language instead of failing silently.
  static List<String> invalidBinds(VpnSettings settings) {
    final out = <String>[];
    for (final b in [settings.socksBind, settings.httpBind]) {
      if (validBind(b) == null) out.add(b);
    }
    return out;
  }

  /// Obfuscation profile given to the core. The core accepts
  /// off|light|balanced|aggressive (plus aliases like gfw/firewall); anything
  /// unknown falls back to its "firewall" preset, so unrecognised values are
  /// harmless, but we always send a documented value.
  static String noizeFor(Protocol protocol, String obfuscation) {
    const known = {'off', 'light', 'balanced', 'aggressive', 'gfw', 'firewall'};
    if (known.contains(obfuscation)) return obfuscation;
    return 'balanced';
  }

  static String _ipToken(IpVersion v) => switch (v) {
        IpVersion.v4 => 'v4',
        IpVersion.v6 => 'v6',
        IpVersion.dual => 'both',
      };

  static Protocol _effective(VpnSettings s, Protocol? override) {
    final p = override ?? s.protocol;
    return p == Protocol.smart ? Protocol.masque : p;
  }

  static bool _masqueFamily(Protocol p) =>
      p == Protocol.masque || p == Protocol.mim;

  /// Value for `AETHER_EXIT_LOC`, or null when the core should not enforce the
  /// rule itself.
  ///
  /// The core parses **either** an allow-list (`DE,SE`) **or** a deny-list
  /// (`!IR,RU`) — a `!` anywhere else is dropped, so the two are never mixed
  /// here. *Any IP but Iran* is a deny-list; *preferred country* is an
  /// allow-list of the wanted countries with the blocked ones removed first,
  /// and a deny-list when that leaves nothing (clearing the preferred list must
  /// never let a blocked exit in — the same rule the client-side filter
  /// applies after the tunnel is up).
  ///
  /// The rule comes from the *effective* values (`VpnSettings`
  /// effectiveExitFilter / effectiveExitPreferred / effectiveExitBlocked),
  /// not the stored filter: a picked Tor exit country overrides the stored
  /// rule while Tor is in the path, so the core enforces the same allow-list
  /// the client-side search enforces — the core relocating the gateway is
  /// the fast path, the client's re-dial is the backstop.
  ///
  /// Except in chain mode: the core's check reads the trace through the
  /// TUNNEL stack (the WARP egress), while the device exit is the hop's.
  /// Enforcing the rule there would kill a tunnel whose hop exit is exactly
  /// what the user asked for, just because the WARP exit is not — the two
  /// enforcers would disagree about the same connection. So in chain mode
  /// the core enforces nothing and the client-side search enforces the rule
  /// against the probed hop exit instead (see [VpnSettings.devicePort] and
  /// the controller's hop probe). In reverse mode the exit IS the tunnel's,
  /// so the core check stays correct there.
  static String? exitLoc(VpnSettings s) {
    if (!s.coreExitLoc || s.exitRulePaused) return null;
    if (isChainHop(s)) return null;
    final blocked = s.effectiveExitBlocked.map((e) => e.toUpperCase()).toList();
    final wanted = s.effectiveExitPreferred.map((e) => e.toUpperCase()).toList();
    switch (s.effectiveExitFilter) {
      case ExitFilter.off:
        return null;
      case ExitFilter.nonIran:
        return blocked.isEmpty ? null : '!${blocked.join(',')}';
      case ExitFilter.preferred:
        final allow = wanted.where((c) => !blocked.contains(c)).toList();
        if (allow.isNotEmpty) return allow.join(',');
        return blocked.isEmpty ? null : '!${blocked.join(',')}';
    }
  }

  /// How often the core re-checks the exit country, in seconds.
  static const int exitLocSecs = 60;

  /// Routing rules that send a destination out of the physical interface
  /// instead of the tunnel — the domain/IP half of split tunneling.
  static List<String> directRules(VpnSettings s) => s.routeDirect;

  /// Destinations refused outright.
  static List<String> blockRules(VpnSettings s) => s.routeBlock;

  /// Whether the effective hop needs Tor's pluggable transports next to the
  /// binary. The effective family is the standalone mode when one is chosen
  /// (it wins over any second hop — a standalone connection has nothing
  /// underneath to carry a second hop through), otherwise the second hop.
  static bool isTor(VpnSettings s) =>
      s.standaloneMode == StandaloneMode.torOnly ||
      (s.standaloneMode == StandaloneMode.standard &&
          (s.secondHop == SecondHop.tor ||
              s.secondHop == SecondHop.torReverse));

  static bool isPsiphon(VpnSettings s) =>
      s.standaloneMode == StandaloneMode.psiphonOnly ||
      (s.standaloneMode == StandaloneMode.standard &&
          (s.secondHop == SecondHop.psiphon ||
              s.secondHop == SecondHop.psiphonReverse));

  /// Whether the effective hop dials the tunnel *through* Psiphon/Tor
  /// (reverse) instead of carrying Psiphon/Tor inside it. A reverse hop
  /// only speaks TCP, so the core refuses WireGuard outright and runs
  /// MASQUE over HTTP/2 instead — see [smartVariant] and [smartLadder].
  static bool isReverseHop(VpnSettings s) => s.isReverseHop;

  /// Whether a second hop carries the device traffic (chain): the hop
  /// listens on its own port and dials out through the tunnel, so the
  /// final exit is the hop's. See [VpnSettings.isChainHop].
  static bool isChainHop(VpnSettings s) => s.isChainHop;

  /// Whether the connection is a slow starter: a standalone Psiphon/Tor
  /// mode, a reverse hop the tunnel must be dialled through, or a chain hop
  /// — Psiphon gets up to 180 s to come up (`AETHER_PSIPHON_READY_SECS`)
  /// and Tor's bootstrap plus bridges usually take a minute or two, so the
  /// traffic validation and the connect budget must wait longer for these
  /// than for a plain WARP tunnel. A chain hop is slow for the same reason
  /// as the others: "connected" is only honest once the hop itself serves,
  /// and the hop starts after the tunnel does.
  static bool isSlowHop(VpnSettings s) =>
      isStandalone(s) || isReverseHop(s) || isChainHop(s);

  /// True for the standalone top-level modes: plain Psiphon or plain Tor on
  /// the proxy port, with no WARP underneath.
  static bool isStandalone(VpnSettings s) => s.isStandaloneHop;

  /// Whether the standalone Psiphon-only / Tor-only modes are verified to
  /// exist in the bundled core *and* to have their helper binaries staged
  /// beside it. Aether 2.3.0, 2.4.0 and 2.5.0 all ship Psiphon (pt/
  /// psiphon-tunnel-core) and Tor (arti + pt/lyrebird) — verified from the
  /// release archives and a live `aether --help` run — and
  /// `fetch_cores.sh` stages those helpers for both builds. A minimum-
  /// version comparison (not a prefix whitelist) so a future core does
  /// not silently lose Psiphon/Tor; the tag form `v2.5.0` the release
  /// workflow injects parses too — the old prefix check rejected it.
  static bool get standaloneHopVerified => coreAtLeast(coreVersion, 2, 3);

  /// Core token for the effective hop: `chain` / `reverse` for a second hop,
  /// `only` for a standalone mode (which wins over any second hop), null
  /// when neither is set.
  static String? _chainToken(VpnSettings s) {
    if (s.isStandaloneHop) return 'only';
    switch (s.secondHop) {
      case SecondHop.off:
        return null;
      case SecondHop.psiphon:
      case SecondHop.tor:
        return 'chain';
      case SecondHop.psiphonReverse:
      case SecondHop.torReverse:
        return 'reverse';
    }
  }

  /// The environment the core runs with:
  ///   AETHER_PROTOCOL / SCAN / IP / NOIZE / SOCKS / CONFIG / QUICK_RECONNECT /
  ///   LOG_LEVEL, then transport-specific keys, the exit lock, the performance
  ///   profile, the optional second hop and the routing rules.
  /// (The `AETHER_*` names are the core's own interface and must stay.)
  static Map<String, String> environment(
    VpnSettings settings, {
    Protocol? override,

    /// Absolute path of the identity file the core may write (aether.toml).
    /// Must live in a per-user writable directory — never next to the exe
    /// (Program Files is read-only for normal users and a failed identity
    /// write is the most common "spins forever" cause on Windows).
    required String configPath,
    String? tmpDir,

    /// Directory the core may use for Tor state and its own files. Defaults to
    /// the config file's directory.
    String? stateDir,

    /// Windows has no firewall mark, so a "direct" destination only leaves the
    /// tunnel when the launcher also installed a bypass route for its address.
    /// Callers pass false on Android, where the core is excluded from the VPN
    /// and can dial any destination directly. Defaults to the real platform so
    /// production behaviour is unchanged.
    bool? windowsMode,
  }) {
    final proto = _effective(settings, override);
    // 2.5.0: a wrong --bind is a hard error. Validate before launch and
    // fall back to the default listener (the controller warns the user
    // via invalidBinds); LAN-share 0.0.0.0 is well-formed and preserved
    // (and UDP over it is fixed upstream, #161).
    final bind = sanitizeBind(
        settings.lanShare && (windowsMode ?? Platform.isWindows)
            ? '0.0.0.0:${settings.socksPort}'
            : settings.socksBind);
    final env = <String, String>{
      'AETHER_PROTOCOL': proto.name,
      'AETHER_SCAN': settings.scan.name,
      'AETHER_IP': _ipToken(settings.ipVersion),
      'AETHER_NOIZE': noizeFor(proto, settings.obfuscation),
      'AETHER_SOCKS': bind,
      'AETHER_CONFIG': configPath,
      'AETHER_QUICK_RECONNECT': settings.quickReconnect ? '1' : '0',
      'AETHER_LOG_LEVEL': switch (settings.logLevel) {
        'error' || 'warn' || 'info' || 'debug' || 'trace' => settings.logLevel,
        _ => 'info',
      },
      // Traffic counters: they feed the live rate meter on the dashboard, and
      // they are the only byte counts Windows has (Android reads the bridge's
      // own counters through the JNI surface).
      'AETHER_STATS': '1',
      'AETHER_STATS_SECS': '5',
    };
    if (_masqueFamily(proto)) {
      env['AETHER_MASQUE_HTTP2'] =
          settings.transport == MasqueTransport.h2 ? '1' : '0';
      final mtu = settings.coreMtuOverride;
      if (mtu > 0) env['AETHER_MASQUE_MTU'] = '$mtu';
      if (settings.transport == MasqueTransport.h2 && settings.fragment) {
        env['AETHER_MASQUE_H2_FRAGMENT'] = '1';
      }
    } else {
      env['AETHER_WG_KEEPALIVE'] = '${settings.keepalive}';
    }
    final peer = settings.endpoint.trim();
    if (peer.isNotEmpty) {
      if (_masqueFamily(proto)) {
        env['AETHER_PEER'] = peer;
      } else {
        env['AETHER_WG_PEER'] = peer;
      }
    }

    // ── speed ──────────────────────────────────────────────────────────────
    final perf = settings.perfToken;
    if (perf != null) env['AETHER_PERF_PROFILE'] = perf;
    final rx = settings.netstackRxBytes;
    final tx = settings.netstackTxBytes;
    if (rx > 0) env['AETHER_NETSTACK_TCP_RX'] = '$rx';
    if (tx > 0) env['AETHER_NETSTACK_TCP_TX'] = '$tx';
    if (settings.tcpConnectSecs > 0) {
      env['AETHER_TCP_CONNECT_SECS'] = '${settings.tcpConnectSecs}';
    }
    if (settings.tcpKeepaliveSecs > 0) {
      env['AETHER_TCP_KEEPALIVE_SECS'] = '${settings.tcpKeepaliveSecs}';
    }
    if (settings.halfCloseSecs > 0) {
      env['AETHER_HALF_CLOSE_SECS'] = '${settings.halfCloseSecs}';
    }

    // ── censorship workarounds ────────────────────────────────────────────
    // 2.5.0 opener: a non-auto choice governs the packet ahead of the h3
    // handshake (STUN / QUIC v2 / nothing), so the older QUIC_V2 toggle
    // is not sent alongside it — two switches for one packet would fight.
    final opener = VpnSettings.normalizeOpener(settings.opener);
    final masqueOuter = _masqueFamily(proto) || proto == Protocol.gool;
    if (opener != 'auto' && masqueOuter) {
      env['AETHER_OPENER'] = opener;
    } else if (!settings.quicV2) {
      env['AETHER_QUIC_V2'] = '0';
    }
    if (settings.ech) env['AETHER_ECH'] = 'auto';
    // 2.5.0 multi-SNI: comma list, validated hostnames only. Empty keeps
    // the upstream auto list.
    final sni = VpnSettings.normalizeSniList(settings.masqueSni);
    if (sni.isNotEmpty && masqueOuter) {
      env['AETHER_MASQUE_SNI'] = sni.join(',');
    }
    // 2.5.0 handshake-via (h3 only, not with IPv6): Psiphon in the picked
    // region makes only the handshake, then traffic moves to this line.
    // Suppressed when a hop already carries the tunnel (reverse /
    // standalone) — stacking two Psiphon carriers is not a thing the
    // core documents. Smart Connect enables it only on its last rung
    // (see smartVariant); a fixed protocol sends it as chosen.
    final handshakeVia = settings.handshakeVia;
    final handshakeActive = handshakeVia.isNotEmpty &&
        masqueOuter &&
        settings.transport == MasqueTransport.h3 &&
        settings.ipVersion != IpVersion.v6 &&
        !isStandalone(settings) &&
        !isReverseHop(settings);
    if (handshakeActive) env['AETHER_HANDSHAKE_VIA'] = handshakeVia;
    // 2.5.0 gool NAT64. `auto` is the upstream default (it already picks
    // a NAT64 the exit rule accepts), so only an explicit pick is sent.
    // An explicit country that the user's exit allow-list would refuse
    // is dropped — the exit rule wins. With handshake-via the core dials
    // gool directly, so NAT64 is not sent either.
    if (proto == Protocol.gool && !handshakeActive) {
      final nat64 = VpnSettings.normalizeNat64(settings.goolNat64);
      if (nat64 != 'auto') {
        final loc = exitLoc(settings);
        final allow = (loc != null && !loc.startsWith('!'))
            ? loc.split(',')
            : null;
        if (nat64 == 'off' || allow == null || allow.contains(nat64)) {
          env['AETHER_NAT64'] = nat64;
        }
      }
    }

    // ── exit country, enforced by the core ────────────────────────────────
    final loc = exitLoc(settings);
    if (loc != null) {
      env['AETHER_EXIT_LOC'] = loc;
      env['AETHER_EXIT_LOC_SECS'] = '$exitLocSecs';
    }

    // ── split tunneling by destination (works on every platform) ─────────
    final direct = SplitRules.coreDirectEntries(settings,
        windows: windowsMode ?? Platform.isWindows);
    final block = SplitRules.normalize(blockRules(settings));
    if (direct.isNotEmpty) env['AETHER_ROUTE_DIRECT'] = direct.join(',');
    if (block.isNotEmpty) env['AETHER_ROUTE_BLOCK'] = block.join(',');

    // ── extra listener for apps that cannot speak SOCKS5 ──────────────────
    if (settings.httpProxy) {
      env['AETHER_HTTP_PROXY'] =
          sanitizeBind(settings.httpBind, fallback: '127.0.0.1:1820');
    }

    // ── second hop: Psiphon / Tor inside the core ─────────────────────────
    final hop = _chainToken(settings);
    if (hop != null) {
      // Both chains serve their own proxy on the same default port; pin it two
      // above ours so it can never collide with the extra HTTP listener.
      final chainBind =
          sanitizeBind('127.0.0.1:${settings.hopPort}', fallback: '127.0.0.1:1821');
      if (isPsiphon(settings)) {
        env['AETHER_PSIPHON'] = hop;
        env['AETHER_PSIPHON_BIND'] = chainBind;
        final region = settings.psiphonRegion.trim().toUpperCase();
        if (region.isNotEmpty) env['AETHER_PSIPHON_REGION'] = region;
        env['AETHER_PSIPHON_MODE'] = settings.psiphonCdn ? 'cdn' : 'auto';
        if (settings.hopHttp) {
          // The hop's own HTTP listener would collide with the tunnel's, so a
          // dedicated port is reserved for it.
          env['AETHER_PSIPHON_HTTP'] = sanitizeBind(
              '127.0.0.1:${settings.hopHttpPort}',
              fallback: '127.0.0.1:1822');
        }
      } else {
        env['AETHER_TOR'] = hop;
        env['AETHER_TOR_BIND'] = chainBind;
        final country = settings.torCountry.trim().toLowerCase();
        if (country.isNotEmpty) env['AETHER_TOR_COUNTRY'] = country;
        if (settings.hopHttp) {
          env['AETHER_TOR_HTTP'] = sanitizeBind(
              '127.0.0.1:${settings.hopHttpPort}',
              fallback: '127.0.0.1:1822');
        }
        // 2.5.0 (#164): Tor through a local password-authenticated proxy.
        // Only when no tunnel carries Tor (Tor-only / Tor reverse) — in
        // chain mode AETHER_UPSTREAM would also reroute the tunnel's own
        // dial-out, which is not what this setting promises. The URL may
        // carry a password: it goes to the core env and nowhere else
        // (never logged; diagnostics show the redacted form). Since
        // 2.5.0 a dead upstream fails closed instead of falling back to
        // direct — surfaced to the user, never silently bypassed.
        if ((isStandalone(settings) || isReverseHop(settings)) &&
            VpnSettings.validTorUpstream(settings.torUpstreamProxy)) {
          env['AETHER_UPSTREAM'] = settings.torUpstreamProxy.trim();
        }
      }
      // Tor keeps its directory cache (and its pluggable transports) beside the
      // identity file instead of inside the read-only app bundle.
      final dir = stateDir ?? configPath;
      final slash = dir.lastIndexOf(RegExp(r'[/\\]'));
      if (slash > 0) {
        env['AETHER_TOR_DIR'] = '${dir.substring(0, slash)}/aether-tor';
        env['AETHER_PSIPHON_DIR'] = '${dir.substring(0, slash)}/aether-psiphon';
      }
    }

    if (tmpDir != null && tmpDir.isNotEmpty) env['TMPDIR'] = tmpDir;
    return env;
  }

  /// Serialised "KEY=VALUE" list for passing through the Android intent.
  static List<String> environmentLines(
    VpnSettings settings, {
    Protocol? override,
    required String configPath,
    String? tmpDir,
    String? stateDir,
  }) {
    return environment(
      settings,
      override: override,
      configPath: configPath,
      tmpDir: tmpDir,
      stateDir: stateDir,
    ).entries.map((e) {
      // Env is re-parsed line-by-line inside the Android service; a newline in
      // a value would inject an extra KEY=VALUE pair.
      final v = e.value.replaceAll(RegExp(r'[\r\n]'), ' ');
      final k = e.key.replaceAll(RegExp(r'[\r\n]'), ' ');
      return '$k=$v';
    }).toList();
  }

  /// Smart Connect ladder. masque appears twice: the first attempt keeps the
  /// chosen carrier and the second forces HTTP/2, because networks that drop
  /// QUIC outright only pass the TCP 443 carrier. The native Android service
  /// also races h3→h2 on its own inside the first attempt; running the h2
  /// attempt again later is harmless.
  static List<Protocol> smartLadder(VpnSettings settings) {
    // A standalone Psiphon-only / Tor-only connection has no WARP underneath
    // to escalate through: walking the five-rung ladder would just re-dial
    // the same only-mode core five times. One rung, the effective protocol
    // (Smart still resolves to MASQUE — the env still needs AETHER_PROTOCOL).
    if (isStandalone(settings)) return [_effective(settings, null)];
    // A reverse hop only speaks TCP: the core refuses WireGuard outright
    // ("tor carries tcp only and warp's wireguard endpoints answer on udp
    // alone"), so a fixed WireGuard protocol becomes MASQUE and the Smart
    // ladder drops its WireGuard rung instead of wasting an attempt on a
    // refusal that is known before dialling.
    if (isReverseHop(settings)) {
      if (settings.protocol == Protocol.wg) return [Protocol.masque];
      if (settings.protocol != Protocol.smart) {
        return [settings.protocol];
      }
      return const [
        Protocol.masque,
        Protocol.masque,
        Protocol.gool,
        Protocol.mim,
      ];
    }
    if (settings.protocol != Protocol.smart) {
      return [settings.protocol];
    }
    return const [
      Protocol.masque,
      Protocol.masque,
      Protocol.wg,
      Protocol.gool,
      Protocol.mim,
    ];
  }

  /// The settings for ladder entry [index]: the chosen protocol plus the
  /// escalation Smart Connect adds after an attempt has failed.
  ///
  /// The failures have an order, and so has the answer to them:
  ///
  /// * **pass 2** rides the **HTTP/2 carrier** (TCP 443) — what a network that
  ///   drops QUIC or UDP 443 lets through — with the ClientHello **fragmented**
  ///   and **ECH** asked for, because a carrier that inspects TLS is matching on
  ///   the server name, and that is exactly what those two hide;
  /// * **later passes** keep ECH on for the MASQUE family: an open QUIC path is
  ///   not worth much if the handshake behind it is being fingerprinted;
  /// * once the whole ladder has been walked (the exit search does that), the
  ///   carrier is flipped on every other pass — a different carrier means a
  ///   different gateway pool, which is the only lever the client has for
  ///   landing in another country.
  ///
  /// [index] is the rung of the *whole search*, not of this pass: the exit
  /// search hands in `epoch * ladder.length + i`, so index 5 of a five-rung
  /// ladder is the first rung of the second pass, and the flip has something to
  /// alternate against.
  static VpnSettings smartVariant(
    VpnSettings base, {
    required int index,
    required List<Protocol> ladder,
    required Protocol proto,
    String? endpoint,
  }) {
    // A reverse hop only speaks TCP: the core refuses WireGuard outright
    // ("tor carries tcp only and warp's wireguard endpoints answer on udp
    // alone"), so a WireGuard rung is rewritten to MASQUE over HTTP/2 —
    // the carrier the core itself uses for reverse hops — instead of
    // sending a combination that is known to fail before dialling.
    final effectiveProto =
        (isReverseHop(base) && proto == Protocol.wg)
            ? Protocol.masque
            : proto;
    final variant = base.copyWithProtocol(effectiveProto);
    final masque =
        effectiveProto == Protocol.masque || effectiveProto == Protocol.mim;
    if (isReverseHop(base) && masque) {
      variant.transport = MasqueTransport.h2;
    }
    // Handshake-via is Smart Connect's last resort: suppressed on every
    // rung except the final one of the pass, where it runs over h3 (the
    // only carrier it supports) after the carrier/SNI flips have failed.
    if (base.protocol == Protocol.smart && ladder.length > 1) {
      if (index % ladder.length != ladder.length - 1) {
        variant.handshakeVia = '';
      } else if (variant.handshakeVia.isNotEmpty) {
        variant.transport = MasqueTransport.h3;
      }
      // The second rung of every pass carries the hidden handshake: it is the
      // rung that runs after the plain QUIC attempt has already failed.
      if (index % ladder.length == 1) {
        variant.transport = MasqueTransport.h2;
        variant.fragment = true;
        variant.ech = true;
      } else if (index > 0 && masque) {
        variant.ech = true;
      }
      // Past the first pass the carrier alternates, rung by rung, so a network
      // that keeps landing the tunnel in a country the user filtered out gets a
      // different gateway pool to choose from. Only the MASQUE family has a
      // carrier to flip; WireGuard does not.
      if (masque &&
          index >= ladder.length &&
          index.isOdd &&
          variant.handshakeVia.isEmpty) {
        variant.transport = variant.transport == MasqueTransport.h3
            ? MasqueTransport.h2
            : MasqueTransport.h3;
        if (variant.transport == MasqueTransport.h2) variant.fragment = true;
      }
    }
    if (endpoint != null && endpoint.isNotEmpty) variant.endpoint = endpoint;
    return variant;
  }
}

/// Snapshot of the core's own traffic counters, parsed from its `--stats` line:
///
/// ```
/// [=] up 1.2 MiB down 8.0 MiB uptime 00:01:31
/// ```
///
/// Windows has no other byte counter (the Android bridge reports its own
/// through the JNI surface), and the same lines double as the live rate meter.
class CoreStats {
  const CoreStats({
    required this.upBytes,
    required this.downBytes,
    this.uptime = Duration.zero,
  });

  final int upBytes;
  final int downBytes;
  final Duration uptime;

  static final _line = RegExp(
    r'\[\=\]\s*up\s+(\S+\s*\S*)\s+down\s+(\S+\s*\S*)\s+uptime\s+(\S+)',
  );

  /// Parses one log line; null when it is not a stats report.
  static CoreStats? parse(String line) {
    final m = _line.firstMatch(line);
    if (m == null) return null;
    final up = bytes(m.group(1));
    final down = bytes(m.group(2));
    if (up == null || down == null) return null;
    return CoreStats(
      upBytes: up,
      downBytes: down,
      uptime: duration(m.group(3) ?? ''),
    );
  }

  /// `"1.2 MiB"`, `"832 KiB"` or `"512 B"` → bytes.
  static int? bytes(String? text) {
    final t = (text ?? '').trim();
    if (t.isEmpty) return null;
    final m = RegExp(r'^([0-9]+(?:\.[0-9]+)?)\s*([A-Za-z]*)$').firstMatch(t);
    if (m == null) return null;
    final value = double.tryParse(m.group(1)!);
    if (value == null) return null;
    final unit = m.group(2)!.toUpperCase();
    final factor = switch (unit) {
      '' || 'B' => 1,
      'K' || 'KB' || 'KIB' => 1024,
      'M' || 'MB' || 'MIB' => 1024 * 1024,
      'G' || 'GB' || 'GIB' => 1024 * 1024 * 1024,
      'T' || 'TB' || 'TIB' => 1024 * 1024 * 1024 * 1024,
      _ => 0,
    };
    if (factor == 0) return null;
    return (value * factor).round();
  }

  /// `00:01:31` or `1d 01:01:01` → a duration.
  static Duration duration(String text) {
    final t = text.trim();
    var days = 0;
    var rest = t;
    final d = RegExp(r'^(\d+)d\s+(.*)$').firstMatch(t);
    if (d != null) {
      days = int.tryParse(d.group(1)!) ?? 0;
      rest = d.group(2)!;
    }
    final parts = rest.split(':');
    if (parts.length != 3) return Duration(days: days);
    final h = int.tryParse(parts[0]) ?? 0;
    final m = int.tryParse(parts[1]) ?? 0;
    final s = int.tryParse(parts[2]) ?? 0;
    return Duration(days: days, hours: h, minutes: m, seconds: s);
  }
}
