import 'dart:io';

import 'app_log.dart';

/// The userspace bridge that carries the SOCKS5 stream into the WinTUN device.
///
/// VoidrauVPN ships more than one on purpose, because a single bridge cannot cover
/// every Windows the app claims to support (8.1 → 11):
///
/// * [tun2socks] — the current xjasonlyu/tun2socks release. It is a **Go**
///   binary and Go ≥ 1.21 requires Windows 10+; on Windows 8.1 the process
///   dies before it can create the adapter.
/// * [tun2socksLegacy] — tun2socks v2.5.1, the last release built with
///   **Go 1.20**, which still runs on Windows 7/8/8.1.
/// * [hev] — the C build of heiher/hev-socks5-tunnel (the same bridge the
///   Android side uses). No Go runtime, so no OS floor above what WinTUN
///   itself needs.
///
/// Every bridge needs `wintun.dll` next to it.
enum TunBackend {
  tun2socks('tun2socks.exe', 'tun2socks'),
  tun2socksLegacy('tun2socks-legacy.exe', 'tun2socks legacy (Go 1.20)'),
  hev('hev-socks5-tunnel.exe', 'hev-socks5-tunnel');

  const TunBackend(this.fileName, this.label);

  /// File name as staged next to `voidrauvpn.exe` (see `scripts/fetch_cores.sh`).
  final String fileName;

  /// Human-readable name for logs and the diagnostics page.
  final String label;
}

/// Windows version facts that decide which bridge to try first.
class WindowsBuild {
  const WindowsBuild(this.build);

  /// `CurrentBuild`: 7601 = Windows 7 SP1, 9200 = 8, 9600 = 8.1,
  /// 10240+ = 10, 22000+ = 11.
  final int build;

  static const unknown = WindowsBuild(0);

  bool get isKnown => build > 0;

  /// Go ≥ 1.21 (what current tun2socks releases are built with) requires
  /// Windows 10 / Server 2016 or newer.
  bool get supportsGoRuntime => build >= 10240;

  String get label {
    if (build <= 0) return 'unknown Windows';
    if (build >= 22000) return 'Windows 11 (build $build)';
    if (build >= 10240) return 'Windows 10 (build $build)';
    if (build >= 9600) return 'Windows 8.1 (build $build)';
    if (build >= 9200) return 'Windows 8 (build $build)';
    if (build >= 7600) return 'Windows 7 (build $build)';
    return 'Windows (build $build)';
  }

  /// `reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v CurrentBuild`
  ///
  /// Works on every supported Windows and is not localized.
  static int parseRegQuery(String text) {
    final m = RegExp(r'CurrentBuild\s+REG_SZ\s+(\d+)').firstMatch(text);
    if (m != null) return int.tryParse(m.group(1)!) ?? 0;
    // Older builds report CurrentBuildNumber instead.
    final n = RegExp(r'CurrentBuildNumber\s+REG_SZ\s+(\d+)').firstMatch(text);
    if (n != null) return int.tryParse(n.group(1)!) ?? 0;
    return 0;
  }

  /// `cmd /c ver` → `Microsoft Windows [Version 6.3.9600]`.
  static int parseVer(String text) {
    final m = RegExp(r'(\d+)\.(\d+)\.(\d+)').firstMatch(text);
    if (m == null) return 0;
    return int.tryParse(m.group(3)!) ?? 0;
  }

  static Future<WindowsBuild> detect() async {
    const key = r'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion';
    try {
      final r = await Process.run('reg', ['query', key]);
      final b = parseRegQuery('${r.stdout}');
      if (b > 0) return WindowsBuild(b);
    } catch (e) {
      AppLog.report('windows_build.registry', e);
    }
    try {
      final r = await Process.run('cmd', ['/c', 'ver']);
      final b = parseVer('${r.stdout}');
      if (b > 0) return WindowsBuild(b);
    } catch (e) {
      AppLog.report('windows_build.ver', e);
    }
    return unknown;
  }
}

/// One row of `netsh interface ipv4 show interfaces`.
class NetInterface {
  const NetInterface({required this.index, required this.name, this.state = ''});

  /// `Idx` column — what `route add ... if <idx>` and `netsh ... interface=`
  /// need. Names are not stable ("Voidrau 2"), indexes are.
  final int index;
  final String name;
  final String state;

  @override
  String toString() => '#$index $name${state.isEmpty ? '' : ' ($state)'}';
}

/// One row of the IPv4 routing table as `route print` prints it:
///
/// ```
/// Active Routes:
/// Network Destination        Netmask          Gateway       Interface  Metric
///           0.0.0.0          0.0.0.0      192.168.1.1     192.168.1.5      25
///           0.0.0.0          0.0.0.0         On-link       198.18.0.1       5
/// ```
///
/// The Gateway column is the only one that can hold free text: Windows prints
/// the localized word “On-link” for a directly attached route — and a route
/// whose gateway is the interface's *own* address (the pattern every TUN VPN
/// uses for its default route) is stored and printed exactly that way. A
/// check that expects an IP in the Gateway column misses the route right
/// after `route add` reported success, which is how a working tunnel ended up
/// reported as “accepted but not in the table” (seen on Windows 8.1).
class RouteLine {
  const RouteLine({
    required this.destination,
    required this.mask,
    required this.gateway,
    required this.interfaceAddress,
    this.metric = 0,
  });

  final String destination;
  final String mask;

  /// Dotted IPv4 — or the localized on-link word (“On-link” in English,
  /// «روی پیوند» in Persian, …).
  final String gateway;

  /// The interface's own address — always a dotted IPv4.
  final String interfaceAddress;
  final int metric;

  bool get isOnLink => !ipPattern.hasMatch(gateway);

  static final ipPattern = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$');

  @override
  String toString() =>
      '$destination/$mask gw=$gateway if=$interfaceAddress m=$metric';
}

/// Parsing helpers for the `netsh` / `route` text output VoidrauVPN has to read on
/// Windows. Kept free of `Process` calls so they are unit-testable anywhere.
class Netsh {
  /// `Idx  Met  MTU  State  Name`. The header is localized, the columns are
  /// not, and the name comes last so it may contain spaces ("Voidrau 2", or
  /// "Loopback Pseudo-Interface 1"). States can contain spaces too ("hardware
  /// not present"), so the split is on the column padding, not on single
  /// spaces.
  static List<NetInterface> parseInterfaces(String text) {
    final rows = <NetInterface>[];
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final m = RegExp(r'^(\d+)\s+(\d+)\s+(\d+)\s+(.*)$').firstMatch(line);
      if (m == null) continue;
      final idx = int.tryParse(m.group(1)!);
      if (idx == null) continue;
      final rest = m.group(4)!.trim();
      final parts = rest.split(RegExp(r'\s{2,}'));
      String state;
      String name;
      if (parts.length >= 2) {
        state = parts.first.trim();
        name = parts.sublist(1).join('  ').trim();
      } else {
        // No padding left to split on: first token is the state, rest the name.
        final single = RegExp(r'^(\S+)\s+(.+)$').firstMatch(rest);
        if (single == null) continue;
        state = single.group(1)!;
        name = single.group(2)!.trim();
      }
      if (name.isEmpty) continue;
      rows.add(NetInterface(index: idx, name: name, state: state));
    }
    return rows;
  }

  /// The adapter WinTUN actually created.
  ///
  /// Windows appends " 2", " 3"… when an interface of the same name is still
  /// registered (a previous session that was hard-killed, or the pointless
  /// `admin=disable` the old code left behind). Assuming the name is exactly
  /// [wanted] made VoidrauVPN configure a dead adapter and then report a routing
  /// failure nobody could act on.
  static NetInterface? findAdapter(List<NetInterface> interfaces, String wanted) {
    for (final i in interfaces) {
      if (i.name.toLowerCase() == wanted.toLowerCase()) return i;
    }
    final numbered = RegExp('^${RegExp.escape(wanted)}\\s+\\d+\$',
        caseSensitive: false);
    for (final i in interfaces) {
      if (numbered.hasMatch(i.name)) return i;
    }
    return null;
  }

  /// Parses the IPv4 route rows of `route print` (full or filtered) into
  /// [RouteLine]s.
  ///
  /// Everything that is not a route row — the interface list, the `===`
  /// separators, the localized section headers, the IPv6 table (different
  /// column order) — is skipped structurally, so the parser works on every
  /// locale and on old builds alike. Columns are padded with at least two
  /// spaces; a localized on-link word may contain a single space, which must
  /// not split the column, so the split is on two-or-more spaces only.
  static List<RouteLine> parseRouteLines(String text) {
    final rows = <RouteLine>[];
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final tokens = raw.trim().split(RegExp(r'\s{2,}'));
      if (tokens.length < 4) continue;
      if (!RouteLine.ipPattern.hasMatch(tokens[0])) continue;
      if (!RouteLine.ipPattern.hasMatch(tokens[1])) continue;
      final metric = int.tryParse(tokens.last);
      if (metric == null) continue;
      final iface = tokens[tokens.length - 2];
      if (!RouteLine.ipPattern.hasMatch(iface)) continue;
      final gateway =
          tokens.sublist(2, tokens.length - 2).join(' ').trim();
      if (gateway.isEmpty) continue;
      rows.add(RouteLine(
        destination: tokens[0],
        mask: tokens[1],
        gateway: gateway,
        interfaceAddress: iface,
        metric: metric,
      ));
    }
    return rows;
  }

  /// True when `route print` shows a default route that goes through the
  /// tunnel — whether Windows stored it with the tunnel address as gateway
  /// or normalized it to an on-link route (its Gateway column then shows a
  /// localized word instead of an IP; see [RouteLine]).
  static bool hasDefaultRoute(String routePrint, String tunIp) {
    for (final row in parseRouteLines(routePrint)) {
      if (row.destination != '0.0.0.0' || row.mask != '0.0.0.0') continue;
      if (row.interfaceAddress == tunIp) return true;
      if (row.gateway == tunIp) return true;
    }
    return false;
  }

  /// True when the tunnel's default route is the one traffic actually
  /// takes: a TUN default exists, and its metric is strictly lower than
  /// every other default route's.
  ///
  /// Presence alone ([hasDefaultRoute]) is not enough — a default route
  /// that loses the metric race leaves the machine direct while the
  /// tunnel looks installed, and the egress probe then measures the raw
  /// line and the gate reads a healthy tunnel as a leak. A tie is not a
  /// win either: with equal metrics Windows may send traffic either way.
  static bool tunDefaultWins(String routePrint, String tunIp) {
    RouteLine? tun;
    var bestPhysical = 1 << 30;
    var physicalFound = false;
    for (final row in parseRouteLines(routePrint)) {
      if (row.destination != '0.0.0.0' || row.mask != '0.0.0.0') continue;
      if (row.interfaceAddress == tunIp || row.gateway == tunIp) {
        if (tun == null || row.metric < tun.metric) tun = row;
      } else {
        physicalFound = true;
        if (row.metric < bestPhysical) bestPhysical = row.metric;
      }
    }
    if (tun == null) return false;
    return !physicalFound || tun.metric < bestPhysical;
  }

  /// The route a packet to [ip] would take: the longest-prefix match
  /// among [rows], lowest metric on ties — the same choice Windows'
  /// own lookup makes. Null when no row covers the address, or the
  /// address is not a dotted IPv4.
  static RouteLine? routeForDestination(List<RouteLine> rows, String ip) {
    final target = _ipv4ToInt(ip.trim());
    if (target == null) return null;
    RouteLine? best;
    var bestPrefix = -1;
    var bestMetric = 1 << 30;
    for (final row in rows) {
      final dest = _ipv4ToInt(row.destination);
      final mask = _ipv4ToInt(row.mask);
      if (dest == null || mask == null) continue;
      if ((target & mask) != dest) continue;
      final prefix = _prefixLength(mask);
      if (prefix > bestPrefix ||
          (prefix == bestPrefix && row.metric < bestMetric)) {
        best = row;
        bestPrefix = prefix;
        bestMetric = row.metric;
      }
    }
    return best;
  }

  static int? _ipv4ToInt(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    var value = 0;
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return null;
      value = (value << 8) | n;
    }
    return value;
  }

  /// Number of leading 1 bits in a netmask (0.0.0.0 → 0,
  /// 255.255.255.255 → 32). Masks from `route print` are contiguous.
  static int _prefixLength(int mask) {
    var n = 0;
    var m = mask;
    while ((m & 0x80000000) != 0) {
      n++;
      m = (m << 1) & 0xFFFFFFFF;
    }
    return n;
  }

  /// The machine's real default gateway, read from `route print`.
  /// Ignores a tunnel gateway so a reconnect after a crash does not capture
  /// our own 198.18.x address as "the" upstream. On-link default routes carry
  /// no usable upstream and are skipped.
  static String? parseGateway(String routePrint, {String? ignore}) {
    for (final row in parseRouteLines(routePrint)) {
      if (row.destination != '0.0.0.0' || row.mask != '0.0.0.0') continue;
      if (!RouteLine.ipPattern.hasMatch(row.gateway)) continue;
      if (row.gateway == ignore) continue;
      if (row.gateway.startsWith('198.18.')) continue;
      return row.gateway;
    }
    return null;
  }

  /// True when `route print -6` shows a global IPv6 default route (`::/0`).
  ///
  /// The IPv6 table has a different column order (`If Metric Network
  /// Destination Gateway`), so this does not reuse [parseRouteLines]: it
  /// looks for `::/0` as a standalone token, which only the destination
  /// column of a default route produces. A machine with link-local IPv6
  /// only has no `::/0` row and nothing to leak; a machine with one sends
  /// dual-stack traffic out of the physical interface unless the tunnel
  /// captures or blocks it.
  static bool hasIpv6DefaultRoute(String routePrint6) {
    for (final raw in routePrint6.split(RegExp(r'\r?\n'))) {
      final tokens = raw.trim().split(RegExp(r'\s+'));
      if (tokens.contains('::/0')) return true;
    }
    return false;
  }
}

/// Process elevation ("is this instance really running as Administrator?").
class Elevation {
  /// `whoami /groups` prints the integrity-level SID: `S-1-16-12288` (High)
  /// for an elevated process, `S-1-16-16384` (System) for a service. SIDs are
  /// the same on every language, and unlike `net session` this does not
  /// depend on the LanmanServer ("Server") service being started — on PCs
  /// where that service is disabled the old check reported *not elevated*
  /// forever, even from a real Administrator prompt.
  static bool parseWhoamiGroups(String text) {
    final t = text.toLowerCase();
    return t.contains('s-1-16-12288') || t.contains('s-1-16-16384');
  }

  /// A `whoami` that runs and shows Medium integrity is authoritative: the
  /// process is *not* elevated, no second opinion needed.
  static Future<bool> check() async {
    try {
      final r = await Process.run('whoami', ['/groups']);
      if (r.exitCode == 0) return parseWhoamiGroups('${r.stdout}');
    } catch (e) {
      AppLog.report('elevation.whoami', e);
    }
    try {
      final r = await Process.run('net', ['session']);
      return r.exitCode == 0;
    } catch (e) {
      AppLog.report('elevation.netSession', e);
    }
    return false;
  }
}

/// Which bridge to try, in which order.
class TunPlan {
  /// [available] is what is actually present next to `voidrauvpn.exe`.
  ///
  /// On Windows 10+ the current Go bridge goes first (the routing code was
  /// written against it); below Windows 10 it goes **last**, because a
  /// Go ≥ 1.21 binary cannot even start there and burning 20 s on it is how
  /// the user ends up staring at "adapter never appeared".
  ///
  /// [preferMapDns] (a Psiphon/Tor chain hop is in the path) puts hev
  /// first regardless: it is the C bridge, with no Go runtime and no
  /// AVX2 floor, so it starts on every machine the chain hop can run on
  /// (the old reason was mapdns — see [HevConfig] — but Windows no
  /// longer enables mapdns: its fake-IP answers break the Windows
  /// resolver, field case 2026-12-08; the engine now uses real DNS on
  /// the adapter instead).
  static List<TunBackend> order({
    required WindowsBuild build,
    required Iterable<TunBackend> available,
    bool preferMapDns = false,
  }) {
    final list = available.toList();
    if (list.length < 2) return list;
    list.sort((a, b) =>
        _rank(a, build, preferMapDns: preferMapDns)
            .compareTo(_rank(b, build, preferMapDns: preferMapDns)));
    return list;
  }

  static int _rank(TunBackend backend, WindowsBuild build,
      {bool preferMapDns = false}) {
    if (preferMapDns) {
      return switch (backend) {
        TunBackend.hev => 0,
        TunBackend.tun2socks => 1,
        TunBackend.tun2socksLegacy => 2,
      };
    }
    if (!build.isKnown) {
      // Unknown version: try the modern bridge, then the legacy one, then hev.
      return switch (backend) {
        TunBackend.tun2socks => 0,
        TunBackend.tun2socksLegacy => 1,
        TunBackend.hev => 2,
      };
    }
    if (build.supportsGoRuntime) {
      return switch (backend) {
        TunBackend.tun2socks => 0,
        TunBackend.hev => 1,
        TunBackend.tun2socksLegacy => 2,
      };
    }
    // Windows 8.1/8/7: the Go 1.20 build first, then the C bridge, and the
    // modern Go build only as a last resort.
    return switch (backend) {
      TunBackend.tun2socksLegacy => 0,
      TunBackend.hev => 1,
      TunBackend.tun2socks => 2,
    };
  }
}

/// `hev-socks5-tunnel` is configured by a YAML file, not by flags.
class HevConfig {
  /// HEV mapdns listener (inside the TUN's /30) and its fake-IP network —
  /// the same values the Android side uses (`NimbusVpnService.kt`).
  /// 240.0.0.0/4 is reserved space that is never routed on the public
  /// internet, so a fake-IP destination can only mean "the bridge knows
  /// the domain name behind this address".
  static const String mapDnsAddress = '198.18.0.2';
  static const String mapDnsNetwork = '240.0.0.0';
  static const String mapDnsNetmask = '240.0.0.0';

  /// The log level handed to hev, whitelisted to the same five levels
  /// validated for the Aether env (`core_args.dart`): the value is
  /// interpolated into YAML, so anything else — a hand-edited preference
  /// carrying a newline, say — must never reach the file (Phase 5.10).
  static String safeLogLevel(String raw) =>
      switch (raw.trim().toLowerCase()) {
        'error' || 'warn' || 'info' || 'debug' || 'trace' =>
          raw.trim().toLowerCase(),
        _ => 'info',
      };


  /// Deliberately **no** `tunnel.ipv4`: hev would stamp a /32 on the adapter
  /// and then fight with the `netsh ... set address` (/30) that the routing
  /// code needs. VoidrauVPN owns address, DNS and routes for every bridge, so the
  /// two bridges stay interchangeable.
  ///
  /// [mapDns] (a Psiphon/Tor chain hop is in the path): the hop's SOCKS
  /// listener has no UDP associate, so DNS sent as UDP through the bridge
  /// dies while cached names keep working ("some sites don't open").
  /// mapdns answers lookups locally with fake IPs and the bridge CONNECTs
  /// by domain name instead, which rides TCP through the hop — the exact
  /// block Android ships in `NimbusVpnService.kt`, keys verified against
  /// hev-socks5-tunnel 2.17.1 (the pinned build). The caller must also
  /// point the adapter DNS at [mapDnsAddress] and route [mapDnsNetwork]/4
  /// into the TUN, or the fake IPs never reach the bridge.
  ///
  /// Windows no longer enables this (field case 2026-12-08): the fake-IP
  /// answers break the Windows resolver, so the tunnel reported
  /// "verified" while no site opened. The engine uses real DNS on the
  /// adapter instead and proves it with a DNS check; the builder keeps
  /// the option for Android.
  static String yaml({
    required String adapterName,
    required int mtu,
    required int socksPort,
    bool ipv6 = false,
    bool mapDns = false,
    String logLevel = 'info',

    /// Speed profile: the bridge moves the packets, so the buffers it splices
    /// through decide how much of the line the rest of the stack can use. The
    /// core's own tier (`AETHER_PERF_PROFILE=high`) cannot help with traffic the
    /// bridge has not handed over yet, which is why the same numbers are applied
    /// here.
    bool fast = false,
  }) {
    final tcpBuffer = fast ? 131072 : 65536;
    final level = safeLogLevel(logLevel);
    // The TCP splice buffer lives on the worker's own stack (upstream's rule:
    // size + 20480), and the old fixed 32768 with a 65536 buffer was an
    // overflow waiting to happen.
    final stack = 20480 + tcpBuffer;
    final udpRecv = fast ? 1048576 : 524288;
    final b = StringBuffer()
      ..writeln('misc:')
      ..writeln('  task-stack-size: $stack')
      ..writeln('  tcp-buffer-size: $tcpBuffer')
      ..writeln('  udp-recv-buffer-size: $udpRecv')
      ..writeln('  max-session-count: 0')
      ..writeln('  connect-timeout: 15000')
      ..writeln('  limit-nofile: 65535')
      ..writeln('  log-level: $level')
      ..writeln('tunnel:')
      // YAML single-quoted scalar: a quote in the name is doubled, so it
      // cannot break out of the value.
      ..writeln("  name: '${adapterName.replaceAll("'", "''")}'")
      ..writeln('  mtu: $mtu')
      ..writeln("  icmp: 'reply'");
    if (ipv6) b.writeln("  ipv6: 'fc00::1'");
    b
      ..writeln('socks5:')
      ..writeln("  address: '127.0.0.1'")
      ..writeln('  port: $socksPort')
      ..writeln("  udp: 'udp'");
    if (mapDns) {
      b
        ..writeln('mapdns:')
        ..writeln('  address: $mapDnsAddress')
        ..writeln('  port: 53')
        ..writeln('  network: $mapDnsNetwork')
        ..writeln('  netmask: $mapDnsNetmask')
        ..writeln('  cache-size: 10000');
    }
    return b.toString();
  }
}

/// Why a bridge could not bring the device up — the text the user sees, so it
/// has to say something they can act on.
class TunFailure {
  const TunFailure(this.backend, this.reason);

  final TunBackend backend;
  final String reason;

  @override
  String toString() => '${backend.fileName}: $reason';
}

/// Exit statuses that mean "this binary cannot run here" rather than "the
/// network is down". Turned into plain language in the failure message.
class ExitCodes {
  /// `STATUS_ILLEGAL_INSTRUCTION` — what a GOAMD64=v3 build does on a CPU
  /// without AVX2 (most pre-2013 hardware, i.e. most Windows 8.1 PCs).
  static const illegalInstruction = 0xC000001D;

  /// `STATUS_DLL_NOT_FOUND` / `STATUS_ENTRYPOINT_NOT_FOUND` — a runtime DLL
  /// (msys-2.0.dll for hev) or an API the OS does not have.
  static const dllNotFound = 0xC0000135;
  static const entrypointNotFound = 0xC0000139;

  /// Dart reports a Windows exit status as a signed 32-bit int.
  static int normalize(int code) => code.toUnsigned(32);

  static String? describe(int code) {
    switch (normalize(code)) {
      case illegalInstruction:
        return 'illegal instruction — this build needs a newer CPU (AVX2)';
      case dllNotFound:
        return 'a required DLL is missing next to the executable';
      case entrypointNotFound:
        return 'an API this build needs does not exist on this Windows';
      default:
        return null;
    }
  }
}

/// Killing the tunnel core *and its helpers* on Windows.
///
/// The core spawns the Psiphon/Tor helpers (`pt\psiphon-tunnel-core.exe`,
/// `pt\lyrebird.exe`) as child processes. Windows has no process-group
/// signal: Dart's `Process.kill` terminates only the core itself, so a
/// force-killed or crashed core leaves its helpers orphaned — and an
/// orphaned psiphon keeps the BoltDB datastore lock in the runtime dir,
/// which makes every later launch die with `tryDatastoreOpenDB ... timed
/// out` / "psiphon stopped before it was ready". Two defences:
///
/// * [taskkillArgs] — `taskkill /T` walks the live process tree, so the
///   helpers die with the core while the parent is still there to walk.
/// * [sweepScript] — a path-scoped sweep for orphans whose parent is
///   already gone (crash, force-close, older builds). It matches the
///   *full executable path* of this install's own binaries only — never
///   a bare image name — so another app's psiphon or a second install
///   is never touched.
class ProcessSweep {
  /// PowerShell single-quoted literal: embedded quotes are doubled.
  static String quote(String path) => "'${path.replaceAll("'", "''")}'";

  /// `taskkill` arguments that force-kill [pid] and its whole tree.
  static List<String> taskkillArgs(int pid) => ['/PID', '$pid', '/T', '/F'];

  /// PowerShell one-liner that stops every running process whose
  /// executable path is exactly one of [exePaths] (this install's core
  /// and pt helpers) and prints one `sweep-kill <pid> <path>` line per
  /// process it stops, so the caller can log what it healed.
  static String sweepScript(List<String> exePaths) {
    final targets = exePaths.map(quote).join(',');
    return '\$targets = @($targets); '
        'Get-Process -ErrorAction SilentlyContinue | '
        'Where-Object { \$_.Path -and (\$targets -contains \$_.Path) } | '
        'ForEach-Object { Write-Output "sweep-kill \$(\$_.Id) \$(\$_.Path)"; '
        'Stop-Process -Id \$_.Id -Force -ErrorAction SilentlyContinue }';
  }
}

/// Orphaned WinTUN adapters: every connect whose bridge is hard-killed
/// (or crashes) leaves the adapter registered, so the next bridge is
/// handed "Voidrau 2", then "Voidrau 3" — the field case reached
/// "Voidrau 6" while Diagnostics showed interface #41, and the stale
/// "Voidrau 4" stayed in the tray as "No Internet access". Disabling an
/// adapter does not free its name, so the sweep *removes* the device
/// (`pnputil /remove-device`, Windows 10 2004+) and only falls back to
/// disabling it where removal is unavailable. Only our own adapter
/// names are ever matched — never another program's adapter.
class WinTunCleanup {
  /// Adapter names VoidrauVPN itself creates: the current base plus the
  /// legacy bases `recover()` already knows about.
  static const List<String> bases = ['Voidrau', 'Nimbus', 'VoidrauVPN'];

  /// True when [name] is one of our adapters: the base name, or the base
  /// with the " N" suffix Windows appends when the name is still taken.
  /// Anything else — including names that merely contain a base — is not
  /// ours and must never be touched.
  static bool isVoidrauName(String name, {List<String>? bases}) {
    final list = bases ?? WinTunCleanup.bases;
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    for (final base in list) {
      if (trimmed.toLowerCase() == base.toLowerCase()) return true;
      final numbered = RegExp(
          '^${RegExp.escape(base)}\\s+\\d+\$', caseSensitive: false);
      if (numbered.hasMatch(trimmed)) return true;
    }
    return false;
  }

  /// Our adapters in [interfaces], except the one at [keepIndex] (the
  /// live tunnel's own adapter, when there is one).
  static List<NetInterface> staleAdapters(
    List<NetInterface> interfaces, {
    List<String>? bases,
    int? keepIndex,
  }) {
    return [
      for (final i in interfaces)
        if (isVoidrauName(i.name, bases: bases) && i.index != keepIndex) i,
    ];
  }

  /// PowerShell that lists our adapters as `Name|PnPDeviceID` lines.
  /// `Get-NetAdapter` exists since Windows 8; the match is anchored so a
  /// "VoidrauX" or "My Voidrau" never matches. Removal itself goes through
  /// pnputil (see [removeDeviceArgs]); this script only *lists*.
  static String pnpListScript({List<String>? bases}) {
    final list = bases ?? WinTunCleanup.bases;
    final clauses = list
        .map((b) => "\$_.Name -match '^${RegExp.escape(b)}( \\d+)?\$'")
        .join(' -or ');
    return 'Get-NetAdapter -ErrorAction SilentlyContinue | '
        'Where-Object { $clauses } | '
        'ForEach-Object { Write-Output "\$(\$_.Name)|\$(\$_.PnPDeviceID)" }';
  }

  /// One `Name|PnPDeviceID` line from [pnpListScript], or null when the
  /// line is not one.
  static ({String name, String instanceId})? parsePnpLine(String line) {
    final parts = line.trim().split('|');
    if (parts.length != 2) return null;
    final name = parts[0].trim();
    final id = parts[1].trim();
    if (name.isEmpty || id.isEmpty) return null;
    return (name: name, instanceId: id);
  }

  /// All `Name|PnPDeviceID` lines in PowerShell output.
  static List<({String name, String instanceId})> parsePnpDevices(
      String text) {
    return [
      for (final line in text.split(RegExp(r'\r?\n'))) parsePnpLine(line),
    ].whereType<({String name, String instanceId})>().toList();
  }

  /// `pnputil` arguments that remove the device with [instanceId].
  /// Needs Windows 10 2004+; anything older (or any failure) falls back
  /// to disabling the adapter, the previous behaviour.
  static List<String> removeDeviceArgs(String instanceId) =>
      ['/remove-device', instanceId];
}
