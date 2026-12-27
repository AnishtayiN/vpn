import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_log.dart';
import 'remote_config.dart';

/// SOCKS5 data-plane probes.
///
/// Everything here speaks SOCKS5 with a *domain* CONNECT (ATYP=3) so name
/// resolution happens inside the tunnel, exactly the path the TUN bridge
/// forwards for apps. Plain HTTP on port 80 is used so no TLS stack is
/// needed; the previous implementation dialled port 443 and then spoke
/// cleartext HTTP on it, which can never succeed — that is why the stats
/// probe always threw and the watchdog tore down healthy connections.
class SocksProbe {
  /// Independent targets on three different operators, mirroring the
  /// reference client's proven-data-plane gate.
  static const _targets = <List<String>>[
    ['www.cloudflare.com', '/cdn-cgi/trace'],
    ['detectportal.firefox.com', '/success.txt'],
    ['connectivitycheck.gstatic.com', '/generate_204'],
  ];

  /// Time left of a probe's *total* budget (Phase 5.7): every stage —
  /// connect, handshake, each read — draws from the same [timeout], so a
  /// probe can no longer overshoot by a multiple of it. Throws when the
  /// budget is spent.
  static Duration _remaining(Stopwatch sw, Duration timeout) {
    final left = timeout - sw.elapsed;
    if (left <= Duration.zero) {
      throw TimeoutException('probe budget of ${timeout.inMilliseconds}ms '
          'exceeded');
    }
    return left;
  }

  /// True when a Cloudflare trace [body] carries both lines the exit
  /// judgement needs, `ip=` and `loc=` (Phase 5.6). A body that is not a
  /// trace at all is "complete" — the early-break rules for other probe
  /// targets must not wait for lines that will never come.
  static bool traceBodyComplete(String body) {
    final map = parseTrace(body);
    if (!map.containsKey('ip') && !map.containsKey('loc')) return true;
    return (map['ip'] ?? '').trim().isNotEmpty &&
        (map['loc'] ?? '').trim().isNotEmpty;
  }

  /// Proves the tunnel can complete a real HTTP request through SOCKS.
  /// Returns the round-trip in ms for the first target that answers,
  /// or throws when every target failed.
  static Future<int> prove({
    String host = '127.0.0.1',
    int port = 1819,
    int attempts = 2,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    Object? lastError;
    // Total budget across attempts and targets (Phase 5.7), not per try.
    final sw = Stopwatch()..start();
    final total = timeout * attempts;
    for (var attempt = 0; attempt < attempts; attempt++) {
      for (final target in _targets) {
        try {
          final result = await httpGet(
            target[0],
            target[1],
            host: host,
            port: port,
            timeout: _remaining(sw, total) < timeout
                ? _remaining(sw, total)
                : timeout,
          );
          return result.pingMs;
        } catch (e) {
          lastError = e;
        }
      }
    }
    throw SocketException('tunnel data-plane proof failed: $lastError');
  }

  /// Proves the **device** VPN (not the SOCKS listener) carries traffic: a
  /// plain HTTP GET with no proxy at all. Once the TUN adapter holds the
  /// default route, the OS has nothing else to send it through, so a successful
  /// reply is proof the adapter, the bridge and the routes really work.
  ///
  /// The first target is an IP literal — it must succeed even when DNS inside
  /// the tunnel is broken, so a routing failure and a DNS failure are not
  /// confused with each other. The domain targets then check name resolution
  /// through the tunnel.
  ///
  /// Connectivity only: a reply that left through the physical line (the
  /// TUN default route installed but not winning) also succeeds here. Use
  /// [deviceExit] + [EgressCheck] when the *egress* has to be proven.
  /// Device-proof targets, HTTPS only (Phase 3 residual): a plain-HTTP
  /// answer can be forged by a captive portal / on-path attacker, so
  /// it must never count as proof the device path carries traffic.
  static const proveDeviceUrls = <String>[
    'https://1.1.1.1/cdn-cgi/trace',
    'https://www.cloudflare.com/cdn-cgi/trace',
    'https://detectportal.firefox.com/success.txt',
  ];

  /// True only for an https probe URL (Phase 3 residual). Remote-config
  /// gate probes already filter to https; _probeUrl enforces it again
  /// so no caller can reintroduce a forgeable plain-HTTP measurement.
  static bool isAllowedProbeUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    if (uri.scheme == 'https') return true;
    // Plain HTTP only to loopback (local test/dev servers): it never
    // leaves the device, so it cannot be forged by an on-path attacker.
    return uri.scheme == 'http' &&
        (uri.host == '127.0.0.1' || uri.host == '::1' || uri.host == 'localhost');
  }

  static Future<int> proveDevice({
    Duration timeout = const Duration(seconds: 12),
    int attempts = 2,
  }) async {
    // `trace` targets must answer with a parseable trace body carrying an
    // `ip=` line — a redirect/captive-portal page never counts as proof.
    // The connectivity-check target must answer with its expected body.
    const targets = <({String url, bool trace})>[
      (url: 'https://1.1.1.1/cdn-cgi/trace', trace: true),
      (url: 'https://www.cloudflare.com/cdn-cgi/trace', trace: true),
      (url: 'https://detectportal.firefox.com/success.txt', trace: false),
    ];
    Object? lastError;
    final sw = Stopwatch()..start();
    final total = timeout * attempts;
    for (var attempt = 0; attempt < attempts; attempt++) {
      for (final target in targets) {
        try {
          final left = _remaining(sw, total);
          final r = await _directGetUri(
            Uri.parse(target.url),
            timeout: left < timeout ? left : timeout,
          );
          if (target.trace) {
            if (traceExit(r.body) == null) {
              throw const SocketException(
                  'trace answer carries no address');
            }
          } else if (!r.body.contains('success')) {
            throw const SocketException(
                'unexpected answer from connectivity check');
          }
          return r.pingMs;
        } catch (e) {
          lastError = e;
        }
      }
    }
    throw SocketException('device VPN data-plane proof failed: $lastError');
  }

  // -- DNS answers ---------------------------------------------------------
  //
  // Field case 2026-12-08: the tunnel was up and the gate said "verified",
  // yet no site opened — the adapter DNS was HEV mapdns (198.18.0.2) and
  // it answers with fake IPs in 240.0.0.0/4, which the Windows resolver
  // will not use at all: `nslookup` showed google.com → 240.0.0.19 (it
  // bypasses the DNS cache) while `ping google.com` failed with
  // "could not find host". A DNS answer is only usable when it names a
  // real, routable address. These validators are pure so the gate's DNS
  // check is unit-testable without a network.

  /// True when [ip] is in the reserved 240.0.0.0/4 range — the fake-IP
  /// network mapdns answers with. Such an address is never routed on the
  /// public internet.
  static bool isFakeIpAddress(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final octets = [for (final p in parts) int.tryParse(p)];
    if (octets.any((o) => o == null || o < 0 || o > 255)) return false;
    return octets.first! >= 240;
  }

  /// True when a DNS answer names an address an app can actually use: a
  /// public IPv4, or a global IPv6. Private, loopback, link-local,
  /// benchmarking (198.18.0.0/15 — the tunnel's own range) and fake-IP
  /// answers are all unusable, however confidently the resolver returned
  /// them.
  static bool isUsableAddress(String ip) {
    final v4 =
        RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(ip);
    if (v4 != null) {
      final o = [1, 2, 3, 4].map((i) => int.parse(v4.group(i)!)).toList();
      if (o.any((n) => n > 255)) return false;
      final a = o[0], b = o[1];
      if (a == 0 || a == 127 || a >= 240) return false;
      if (a == 10) return false;
      if (a == 172 && b >= 16 && b <= 31) return false;
      if (a == 192 && b == 168) return false;
      if (a == 169 && b == 254) return false;
      if (a == 198 && b == 18) return false; // 198.18.0.0/15 benchmarking
      return true;
    }
    // IPv6: global unicast only — no loopback, link-local, unique-local
    // or multicast. The shape check keeps garbage out; the prefix checks
    // keep non-global answers out.
    final lower = ip.toLowerCase();
    if (!lower.contains(':')) return false;
    if (!RegExp(r'^[0-9a-f:%.\[\]]+$').hasMatch(lower)) return false;
    if (lower == '::1') return false;
    if (lower.startsWith('fe8') ||
        lower.startsWith('fe9') ||
        lower.startsWith('fea') ||
        lower.startsWith('feb')) {
      return false; // fe80::/10 link-local
    }
    if (lower.startsWith('fc') || lower.startsWith('fd')) {
      return false; // fc00::/7 unique-local
    }
    if (lower.startsWith('ff')) return false; // ff00::/8 multicast
    return true;
  }

  /// True when at least one answer in [ips] is usable (see
  /// [isUsableAddress]).
  static bool hasUsableAnswer(Iterable<String> ips) =>
      ips.any(isUsableAddress);

  /// Resolves a real hostname through the **device** path — Dart's
  /// [InternetAddress.lookup] uses the system resolver, exactly the path
  /// that was broken in the field case — and requires a usable, non-fake
  /// answer. Returns the first usable address together with the host that
  /// answered it, or null with a detail string when nothing usable came
  /// back. Never throws: a DNS failure is a measurement to report, not an
  /// exception to propagate.
  static Future<({String? ip, String host, String detail})> proveDns({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    const hosts = ['www.cloudflare.com', 'detectportal.firefox.com'];
    Object? lastError;
    for (final host in hosts) {
      try {
        final addrs = await InternetAddress.lookup(host).timeout(timeout);
        final strings = addrs.map((a) => a.address).toList();
        final usable = strings.firstWhere(
          isUsableAddress,
          orElse: () => '',
        );
        if (usable.isNotEmpty) {
          return (ip: usable, host: host, detail: '$host → $usable');
        }
        lastError =
            '$host answered with unusable address(es): ${strings.join(', ')}';
      } catch (e) {
        lastError = e;
      }
    }
    return (ip: null, host: '', detail: '$lastError');
  }

  /// The literal IPs the egress gate measures the device path with
  /// (see [defaultEgressProbeUrls] and [_ipv6EgressProbeUrl]): the
  /// gate's ruler. A bypass route for one of them sends the probe
  /// itself out of the physical line, and the gate would read its own
  /// measurement as a leak (field case 2026-12-08: the gate tore a
  /// healthy tunnel down with "device traffic bypasses the tunnel").
  /// So the engine never installs a bypass for these, and a reading
  /// taken via one of them while bypassed is invalid, not a leak.
  static const egressProbeTargetIps = <String>{
    '1.1.1.1',
    '1.0.0.1',
    '2606:4700:4700::1111',
  };

  /// True when [ip] is one of the egress gate's measurement targets.
  static bool isEgressProbeTargetIp(String ip) =>
      egressProbeTargetIps.contains(ip.trim());

  /// Ordered egress-probe URLs for the device path. HTTPS IP literals
  /// first: they need no DNS at all, and Cloudflare's edge certificate
  /// carries the IP SANs (verified: `subjectAltName: host "1.1.1.1"
  /// matched cert's IP address`), so Dart's TLS validation accepts them.
  /// The IPv6 literal is appended only when the machine actually has a
  /// global IPv6 address (see [deviceExitDetailed]). HTTPS only: a
  /// plain-HTTP probe answer can be forged by an on-path attacker, and
  /// `http://1.1.1.1/cdn-cgi/trace` answers 301 with an HTML body that
  /// carries no `ip=` line anyway. The hostname target is last, because
  /// it depends on DNS, which is exactly the path that can bypass the
  /// tunnel (WSANO_DATA, errno 11004, on a filtered line). Configurable
  /// via remote config (the gate's `probes`); these built-ins are the
  /// fallback when no server list arrives.
  static const defaultEgressProbeUrls = <String>[
    'https://1.1.1.1/cdn-cgi/trace',
    'https://1.0.0.1/cdn-cgi/trace',
    'https://www.cloudflare.com/cdn-cgi/trace',
  ];

  static const _ipv6EgressProbeUrl =
      'https://[2606:4700:4700::1111]/cdn-cgi/trace';

  /// The egress the **device** path presents: a plain HTTP GET (no proxy)
  /// to a Cloudflare trace target, parsed for `ip=`/`loc=`.
  ///
  /// This is the address the machine's own traffic leaves from — through
  /// the TUN when the TUN captures it, through the physical line when it
  /// does not. It is the counterpart of [exitInfo] (which dials SOCKS
  /// explicitly and therefore only ever proves the *listener*): comparing
  /// the two is how a TUN that routes nowhere is caught instead of being
  /// published as "connected" on the strength of the SOCKS probe alone.
  static Future<({String ip, String country, int pingMs})> deviceExit({
    Duration timeout = const Duration(seconds: 8),
    int attempts = 2,
  }) async {
    final r = await deviceExitDetailed(timeout: timeout, attempts: attempts);
    if (r.ip == null || r.ip!.isEmpty) {
      throw SocketException(
          'device egress lookup failed: ${r.attempts.isEmpty ? 'no probes configured' : r.attempts.last}');
    }
    return (ip: r.ip!, country: r.country, pingMs: r.pingMs ?? 0);
  }

  /// The device path's egress, measured without depending on DNS: HTTPS
  /// IP-literal trace endpoints first, the rest only if every literal
  /// failed. Probes inside one group run in parallel under a ~20 s total
  /// budget across all attempts (the old sequential loop burned up to
  /// 2 attempts x 6 URLs x 8 s = 96 s of spinner before "connected").
  /// Never throws: when no probe can run at all the result carries
  /// `ip == null` and the per-probe attempts, so the caller can tell
  /// "nothing could be measured" ([EgressVerdict.probeFailed]) apart
  /// from "measured and leaking" ([EgressVerdict.leaked]).
  ///
  /// [probeUrls] overrides [defaultEgressProbeUrls] (remote-config gate
  /// settings); an empty list falls back to the built-ins.
  static Future<DeviceEgressResult> deviceExitDetailed({
    List<String>? probeUrls,
    Duration timeout = const Duration(seconds: 8),
    int attempts = 2,
  }) async {
    final urls = List<String>.from(
        (probeUrls == null || probeUrls.isEmpty)
            ? defaultEgressProbeUrls
            : probeUrls);
    // The IPv6 literal only when the machine has a global IPv6 address,
    // right after the HTTPS IP literals so a working v4 tunnel wins.
    if (await _hasGlobalIpv6() &&
        !urls.any((u) => u.contains('2606:4700:4700::1111'))) {
      final at = urls.indexWhere((u) => !_isHttpsIpLiteral(u));
      urls.insert(at == -1 ? urls.length : at, _ipv6EgressProbeUrl);
    }
    // Total budget across every attempt and group: the gate must not
    // keep the user waiting past ~20 s for a measurement.
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    final log = <String>[];
    for (var attempt = 0; attempt < attempts; attempt++) {
      // HTTPS IP literals first (no DNS at all), in parallel; the
      // remaining URLs only if every literal failed.
      final groups = <List<String>>[
        urls.where(_isHttpsIpLiteral).toList(),
        urls.where((u) => !_isHttpsIpLiteral(u)).toList(),
      ];
      for (final group in groups) {
        if (group.isEmpty) continue;
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          return DeviceEgressResult(attempts: log);
        }
        final perProbe = remaining < timeout ? remaining : timeout;
        final results =
            await Future.wait(group.map((url) => _probeUrl(url, perProbe)));
        for (var i = 0; i < group.length; i++) {
          final r = results[i];
          log.add(r.log);
          if (r.ip != null) {
            return DeviceEgressResult(
              ip: r.ip,
              country: r.country,
              pingMs: r.pingMs,
              attempts: log,
              probeUrl: group[i],
            );
          }
        }
        if (DateTime.now().isAfter(deadline)) {
          return DeviceEgressResult(attempts: log);
        }
      }
    }
    return DeviceEgressResult(attempts: log);
  }

  /// One egress probe: the log line for Diagnostics plus the parsed
  /// exit when the answer carried one. Never throws.
  static Future<({String log, String? ip, String country, int? pingMs})>
      _probeUrl(String url, Duration timeout) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !isAllowedProbeUrl(url)) {
      return (
        log: '$url → skipped (not an https URL)',
        ip: null,
        country: '',
        pingMs: null,
      );
    }
    try {
      final r = await _directGetUri(uri, timeout: timeout);
      final exit = traceExit(r.body);
      if (exit == null) {
        return (
          log: '$url → no address in the answer',
          ip: null,
          country: '',
          pingMs: null,
        );
      }
      return (
        log: '$url → ${exit.ip} '
            '(${exit.country.isEmpty ? '??' : exit.country})',
        ip: exit.ip,
        country: exit.country,
        pingMs: r.pingMs,
      );
    } catch (e) {
      return (log: '$url → $e', ip: null, country: '', pingMs: null);
    }
  }

  /// True for an `https://<IP literal>/...` URL: no DNS, no spoofable
  /// plain-HTTP answer — the probe group that always runs first.
  static bool _isHttpsIpLiteral(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') return false;
    return InternetAddress.tryParse(uri.host) != null;
  }

  /// True when an interface holds a global (non-link-local) IPv6 address.
  /// Best effort: any failure means "no IPv6" and the v6 probe is skipped.
  static Future<bool> _hasGlobalIpv6() async {
    try {
      final ifs = await NetworkInterface.list(
          includeLoopback: false, includeLinkLocal: false);
      for (final i in ifs) {
        for (final a in i.addresses) {
          if (a.type == InternetAddressType.IPv6) return true;
        }
      }
    } catch (e) {
      AppLog.report('socks_probe.hasGlobalIpv6', e);
    }
    return false;
  }

  /// `ip=`/`loc=` out of a Cloudflare trace body, or null when the body
  /// carries no usable address. Pure, so the parsing is unit-testable
  /// without a network.
  static ({String ip, String country})? traceExit(String body) {
    final map = parseTrace(body);
    final ip = (map['ip'] ?? '').trim();
    if (ip.isEmpty) return null;
    return (ip: ip, country: countryCode(map['loc'] ?? ''));
  }

  /// The single direct-GET helper (no proxy): a plain request against a
  /// full URL, https or http. It rejects 3xx: a redirect body (e.g. the
  /// 301 HTML `http://1.1.1.1/cdn-cgi/trace` answers) carries no trace
  /// address, so accepting it would silently measure nothing.
  static Future<({String body, int pingMs})> _directGetUri(
    Uri uri, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final sw = Stopwatch()..start();
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      // Never inherit a proxy: the point is to test the adapter itself.
      client.findProxy = (_) => 'DIRECT';
      // One total budget for connect + headers + body (Phase 5.7).
      final request =
          await client.getUrl(uri).timeout(_remaining(sw, timeout));
      request.followRedirects = false;
      final response =
          await request.close().timeout(_remaining(sw, timeout));
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(_remaining(sw, timeout));
      sw.stop();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw SocketException('HTTP ${response.statusCode} from $uri');
      }
      return (body: body, pingMs: sw.elapsedMilliseconds);
    } finally {
      client.close(force: true);
    }
  }

  /// Cloudflare trace through the tunnel (ping + exit IP + colo).
  static Future<({String body, int pingMs})> cloudflareTrace({
    String host = '127.0.0.1',
    int port = 1819,
  }) async {
    final r = await httpsGet(
      'www.cloudflare.com',
      '/cdn-cgi/trace',
      host: host,
      port: port,
      timeout: const Duration(seconds: 12),
    );
    return (body: r.body, pingMs: r.pingMs);
  }

  /// The public IP this machine shows **without** the tunnel, read on the raw
  /// interface — DHCP, carrier NAT and the ISP's own transparent proxies
  /// included.
  ///
  /// This is the counterpart of [exitInfo], and the only honest way to answer
  /// "is the VPN actually carrying my traffic?": when both report the same
  /// address, the traffic leaving the machine is the *line's*, not the exit's,
  /// and any "exit country" shown elsewhere is really the user's own.
  static Future<({String ip, String country, int pingMs})> rawInfo({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    Object? lastError;
    ({String ip, String country, int pingMs})? partial;
    final sw = Stopwatch()..start();
    // HTTPS IP-literal trace, direct (no SOCKS): a plain-HTTP answer on
    // the raw line can be forged by the ISP's transparent proxy, which
    // would fake the leak check's "raw" side (Phase 2.2).
    for (final url in defaultEgressProbeUrls) {
      try {
        final left = _remaining(sw, timeout);
        final r = await _directGetUri(Uri.parse(url),
            timeout: left < const Duration(seconds: 8)
                ? left
                : const Duration(seconds: 8));
        final exit = traceExit(r.body);
        if (exit == null) {
          throw const SocketException('no address in the answer');
        }
        // Parse until both ip= and loc= are in hand (Phase 5.6): an
        // answer with an address but no country is kept as a fallback
        // while the remaining endpoints get their chance.
        if (exit.country.isNotEmpty) {
          return (ip: exit.ip, country: exit.country, pingMs: r.pingMs);
        }
        partial ??= (ip: exit.ip, country: exit.country, pingMs: r.pingMs);
      } catch (e) {
        lastError = e;
      }
    }
    if (partial != null) return partial;
    throw SocketException('raw address lookup failed: $lastError');
  }

  /// HTTPS exit-lookup endpoints, raced in parallel by [exitInfo].
  ///
  /// Field case 2026-12-27 (v1.10.2): connected and stable through a
  /// Psiphon chain hop, stats live, but the exit IP/country card stayed
  /// skeleton for minutes. The lookup had exactly two chances —
  /// `www.cloudflare.com/cdn-cgi/trace`, then `ipapi.co/json/` — tried
  /// one after the other inside one budget. Both are exactly the kind
  /// of endpoint a shared Psiphon egress gets refused by (Cloudflare
  /// bot/403 answers and ipapi.co's per-IP free quota, exhausted by
  /// every other user of the same exit address, are the usual shapes;
  /// a hung TLS handshake eats the budget the same way). One refused
  /// or hung endpoint must not decide the card, so several independent
  /// operators are raced and the first complete answer wins.
  /// All HTTPS: the exit country decides the exit filter, so a
  /// forgeable plain-HTTP answer must never supply it (Phase 2.2).
  static const exitEndpoints =
      <({String name, String path, bool trace})>[
    (name: 'www.cloudflare.com', path: '/cdn-cgi/trace', trace: true),
    // IP literal: no DNS inside the hop, and Cloudflare's edge cert
    // carries the 1.1.1.1 IP SAN, so TLS validation still passes.
    (name: '1.1.1.1', path: '/cdn-cgi/trace', trace: true),
    (name: 'ipapi.co', path: '/json/', trace: false),
    (name: 'ipwho.is', path: '/', trace: false),
    (name: 'api.country.is', path: '/', trace: false),
    (name: 'ipinfo.io', path: '/json', trace: false),
    (name: 'freeipapi.com', path: '/api/json', trace: false),
  ];

  /// `ip`/`country` out of a geo API's JSON body, or null when the body
  /// carries neither. The providers disagree on key names
  /// (`country_code`, `countryCode`, `country`, `ipAddress`, …), so all
  /// known spellings are read; the country still has to survive
  /// [countryCode], so a full country *name* never leaks through as a
  /// code. Pure, so the parsing is unit-testable without a network.
  static ({String ip, String country})? geoExit(String body) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final map = decoded;
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = map[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return '';
    }

    final ip = pick(const ['ip', 'ipAddress', 'query']);
    final cc = countryCode(
        pick(const ['country_code', 'countryCode', 'country_code2', 'country']));
    if (ip.isEmpty && cc.isEmpty) return null;
    return (ip: ip, country: cc);
  }

  /// Exit facts for the dashboard: the public IP the tunnel presents and the
  /// country that IP is registered in — this is the "VPN's own IP" the user
  /// sees after connecting.
  ///
  /// Every endpoint in [exitEndpoints] is asked at once through the same
  /// SOCKS listener, each capped by the total [timeout]; the first answer
  /// carrying both an IP and a country wins, a partial answer (IP only, or
  /// an anonymised `loc=XX`/`T1`) is kept as a fallback while the rest
  /// finish, and when nothing answers the thrown error names every
  /// endpoint's failure so Diagnostics shows *why* the card is empty
  /// instead of one opaque last error. Each failure is also reported to
  /// [AppLog] (throttled per endpoint) for the same reason.
  ///
  /// [fetch] is a test seam: production passes null and the real
  /// [httpsGet] runs; tests inject answers/failures per endpoint.
  static Future<({String ip, String country, String colo, int pingMs})> exitInfo({
    String host = '127.0.0.1',
    int port = 1819,
    Duration timeout = const Duration(seconds: 12),
    Future<({String body, int pingMs})> Function(
            ({String name, String path, bool trace}) endpoint,
            Duration timeout)?
        fetch,
  }) async {
    final doFetch = fetch ??
        (endpoint, budget) => httpsGet(endpoint.name, endpoint.path,
            host: host, port: port, timeout: budget);
    final completer =
        Completer<({String ip, String country, String colo, int pingMs})>();
    ({String ip, String country, String colo, int pingMs})? partial;
    final failures = <String>[];
    var pending = exitEndpoints.length;

    void settle() {
      if (completer.isCompleted) return;
      if (partial != null) {
        completer.complete(partial);
      } else {
        completer.completeError(SocketException(
            'exit lookup failed: ${failures.join('; ')}'));
      }
    }

    // The total budget bounds the race even if an endpoint ignores its
    // own cap; whatever partial answer arrived by then still counts.
    final budgetTimer = Timer(timeout, settle);
    for (final endpoint in exitEndpoints) {
      unawaited(() async {
        try {
          final r = await doFetch(endpoint, timeout);
          final ({String ip, String country, String colo, int pingMs}) exit;
          if (endpoint.trace) {
            final map = parseTrace(r.body);
            exit = (
              ip: (map['ip'] ?? '').trim(),
              country: countryCode(map['loc'] ?? ''),
              colo: (map['colo'] ?? '').trim(),
              pingMs: r.pingMs,
            );
          } else {
            final geo = geoExit(r.body);
            exit = (
              ip: geo?.ip ?? '',
              country: geo?.country ?? '',
              colo: '',
              pingMs: r.pingMs,
            );
          }
          if (exit.ip.isNotEmpty && exit.country.isNotEmpty) {
            if (!completer.isCompleted) completer.complete(exit);
          } else if (exit.ip.isNotEmpty || exit.country.isNotEmpty) {
            // Partial: keep the most complete one seen (an IP beats a
            // bare country for the card) and let the race continue.
            final cur = partial;
            if (cur == null ||
                (cur.ip.isEmpty && exit.ip.isNotEmpty) ||
                (cur.country.isEmpty && exit.country.isNotEmpty)) {
              partial = (
                ip: exit.ip.isNotEmpty ? exit.ip : (cur?.ip ?? ''),
                country:
                    exit.country.isNotEmpty ? exit.country : (cur?.country ?? ''),
                colo: exit.colo.isNotEmpty ? exit.colo : (cur?.colo ?? ''),
                pingMs: exit.pingMs,
              );
            }
          } else {
            failures.add('${endpoint.name}: empty answer');
            AppLog.report('socks_probe.exitInfo.${endpoint.name}',
                'empty answer');
          }
        } catch (e) {
          failures.add('${endpoint.name}: $e');
          AppLog.report('socks_probe.exitInfo.${endpoint.name}', e);
        } finally {
          pending--;
          if (pending == 0) settle();
        }
      }());
    }
    try {
      return await completer.future;
    } finally {
      budgetTimer.cancel();
    }
  }

  /// Normalises a country code coming from a trace/geo API. Empty string means
  /// "unknown" — `XX` and `T1` are the anonymised placeholders the APIs use.
  static String countryCode(String raw) {
    final v = raw.trim().toUpperCase();
    if (v.length != 2) return '';
    if (v == 'XX' || v == 'T1' || v == 'A1' || v == 'A2') return '';
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(v)) return '';
    return v;
  }

  /// One SOCKS5 CONNECT + HTTP/1.0 GET against `target:80`.
  static Future<({String body, int pingMs})> httpGet(
    String name,
    String path, {
    String host = '127.0.0.1',
    int port = 1819,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sw = Stopwatch()..start();
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    final stash = <int>[];
    final iter = StreamIterator<List<int>>(socket);
    // [timeout] is the total budget for the whole probe (Phase 5.7).

    Future<Uint8List> readN(int n) async {
      while (stash.length < n) {
        if (!await iter.moveNext().timeout(_remaining(sw, timeout))) {
          throw const SocketException('SOCKS short read');
        }
        stash.addAll(iter.current);
      }
      final out = Uint8List.fromList(stash.take(n).toList());
      stash.removeRange(0, n);
      return out;
    }

    try {
      // Greeting: version 5, one method, no-auth.
      socket.add(Uint8List.fromList([0x05, 0x01, 0x00]));
      await socket.flush().timeout(_remaining(sw, timeout));
      final greet = await readN(2);
      if (greet[0] != 0x05 || greet[1] != 0x00) {
        throw const SocketException('SOCKS5 handshake failed');
      }
      final target = utf8.encode(name);
      final req = BytesBuilder()
        ..add([0x05, 0x01, 0x00, 0x03, target.length])
        ..add(target)
        ..add([0x00, 0x50]); // port 80, plain HTTP
      socket.add(req.toBytes());
      await socket.flush().timeout(_remaining(sw, timeout));
      final reply = await readN(4);
      if (reply[1] != 0x00) {
        throw SocketException('SOCKS connect status ${reply[1]}');
      }
      // Drain BND.ADDR per ATYP.
      if (reply[3] == 0x01) {
        await readN(6);
      } else if (reply[3] == 0x04) {
        await readN(18);
      } else if (reply[3] == 0x03) {
        final n = (await readN(1))[0];
        await readN(n + 2);
      }
      socket.add(utf8.encode(
        'GET $path HTTP/1.0\r\nHost: $name\r\nUser-Agent: voidrau-probe\r\n\r\n',
      ));
      await socket.flush().timeout(_remaining(sw, timeout));
      final chunks = BytesBuilder()..add(stash);
      stash.clear();
      var statusOk = false;
      while (await iter.moveNext().timeout(_remaining(sw, timeout))) {
        chunks.add(iter.current);
        final text = utf8.decode(chunks.toBytes(), allowMalformed: true);
        final headEnd = text.indexOf('\r\n\r\n');
        if (headEnd == -1 && chunks.length > 8192) break;
        if (headEnd != -1) {
          final statusLine = text.split('\r\n').first;
          // Phase 2.2 fail-closed: a 301/302 is a captive portal or a
          // redirect body, never proof of a healthy tunnel.
          statusOk = isSuccessStatusLine(statusLine);
          final body = text.substring(headEnd + 4);
          if (statusOk &&
              (statusLine.contains(' 204') ||
                  chunks.length > 8192 ||
                  // A trace body is only done once ip= AND loc= arrived
                  // (Phase 5.6); other bodies end at the first bytes.
                  (body.isNotEmpty && traceBodyComplete(body)))) {
            break;
          }
          if (chunks.length > 16384) break;
        }
      }
      sw.stop();
      if (!statusOk) {
        throw const SocketException('no valid HTTP response through tunnel');
      }
      final text = utf8.decode(chunks.takeBytes(), allowMalformed: true);
      final headEnd = text.indexOf('\r\n\r\n');
      final body = headEnd == -1 ? text : text.substring(headEnd + 4);
      return (body: body, pingMs: sw.elapsedMilliseconds);
    } finally {
      await iter.cancel();
      socket.destroy();
    }
  }

  /// True only for HTTP 200/204 status lines. Redirects (3xx) are
  /// captive-portal/redirect answers and must never count as liveness
  /// or exit proof (Phase 2.2). Pure for unit tests.
  static bool isSuccessStatusLine(String statusLine) {
    if (!statusLine.startsWith('HTTP/')) return false;
    final parts = statusLine.split(' ');
    if (parts.length < 2) return false;
    final code = int.tryParse(parts[1]);
    return code == 200 || code == 204;
  }

  /// HTTPS GET through SOCKS5 (CONNECT 443 + TLS with SNI/cert validation
  /// for [name]). Exit-country answers are only trusted over TLS: a
  /// hostile exit can forge a plain-HTTP `loc=` (Phase 2.2).
  static Future<({String body, int pingMs})> httpsGet(
    String name,
    String path, {
    String host = '127.0.0.1',
    int port = 1819,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sw = Stopwatch()..start();
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    final stash = <int>[];
    final iter = StreamIterator<List<int>>(socket);
    // [timeout] is the total budget for the whole probe (Phase 5.7).
    Future<Uint8List> readN(int n) async {
      while (stash.length < n) {
        if (!await iter.moveNext().timeout(_remaining(sw, timeout))) {
          throw const SocketException('SOCKS short read');
        }
        stash.addAll(iter.current);
      }
      final out = Uint8List.fromList(stash.take(n).toList());
      stash.removeRange(0, n);
      return out;
    }

    SecureSocket? secure;
    try {
      socket.add(Uint8List.fromList([0x05, 0x01, 0x00]));
      await socket.flush().timeout(_remaining(sw, timeout));
      final greet = await readN(2);
      if (greet[0] != 0x05 || greet[1] != 0x00) {
        throw const SocketException('SOCKS5 handshake failed');
      }
      // CONNECT target: an IP literal goes as ATYP 1/4 (no DNS inside
      // the hop — the 1.1.1.1 trace endpoint exists for exactly the
      // case where name resolution through the hop is what is broken);
      // a hostname stays ATYP 3 so resolution happens in the tunnel.
      final literal = InternetAddress.tryParse(name);
      final req = BytesBuilder()..add([0x05, 0x01, 0x00]);
      if (literal != null) {
        req
          ..add([literal.type == InternetAddressType.IPv6 ? 0x04 : 0x01])
          ..add(literal.rawAddress);
      } else {
        final target = utf8.encode(name);
        req
          ..add([0x03, target.length])
          ..add(target);
      }
      req.add([0x01, 0xbb]); // port 443
      socket.add(req.toBytes());
      await socket.flush().timeout(_remaining(sw, timeout));
      final reply = await readN(4);
      if (reply[1] != 0x00) {
        throw SocketException('SOCKS connect status ${reply[1]}');
      }
      if (reply[3] == 0x01) {
        await readN(6);
      } else if (reply[3] == 0x04) {
        await readN(18);
      } else if (reply[3] == 0x03) {
        final n = (await readN(1))[0];
        await readN(n + 2);
      }
      if (stash.isNotEmpty) {
        throw const SocketException('unexpected bytes before TLS');
      }
      await iter.cancel();
      secure = await SecureSocket.secure(socket, host: name)
          .timeout(_remaining(sw, timeout));
      // A browser-shaped request: several geo/trace operators answer
      // bot-shaped user agents (the old `voidrau-probe`) with 403/429,
      // which through a shared Psiphon egress reads as "no exit".
      secure.write('GET $path HTTP/1.1\r\n'
          'Host: $name\r\n'
          'User-Agent: Mozilla/5.0 (Linux; Android 14) '
          'AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/131.0.0.0 Mobile Safari/537.36\r\n'
          'Accept: */*\r\n'
          'Accept-Encoding: identity\r\n'
          'Connection: close\r\n\r\n');
      await secure.flush().timeout(_remaining(sw, timeout));
      final chunks = BytesBuilder();
      await for (final data in secure.timeout(_remaining(sw, timeout))) {
        // Stream.timeout is an idle timeout; the total budget is checked
        // on every chunk so a slow drip cannot stretch the probe.
        _remaining(sw, timeout);
        chunks.add(data);
        if (chunks.length > 65536) break;
        // Stop only when the HTTP framing says the body is whole
        // (Content-Length reached, or the terminal chunk arrived).
        // The old early break — "a body with no ip=/loc= lines is
        // complete" — fired on the first chunk of every JSON geo
        // answer, so a multi-chunk reply was decoded truncated and
        // the fallback endpoint could never succeed through a hop
        // that splits its writes.
        if (httpsResponseComplete(chunks.toBytes())) break;
      }
      sw.stop();
      final parsed = parseHttpsResponse(chunks.takeBytes());
      if (!isSuccessStatusLine(parsed.statusLine)) {
        throw SocketException(
            'HTTPS probe status: ${parsed.statusLine} from $name');
      }
      return (body: parsed.body, pingMs: sw.elapsedMilliseconds);
    } finally {
      secure?.destroy();
      socket.destroy();
    }
  }

  /// True when [raw] holds a whole HTTP response: headers plus a body
  /// that satisfies its framing (Content-Length bytes, or the terminal
  /// 0-chunk of a chunked body). A response with neither header is only
  /// complete at stream close, so this stays false and the caller reads
  /// to EOF. Pure, for unit tests.
  static bool httpsResponseComplete(List<int> raw) {
    final headEnd = _headerEnd(raw);
    if (headEnd == -1) return false;
    final headers = _parseHeaders(raw, headEnd);
    final bodyLength = raw.length - (headEnd + 4);
    if (headers['transfer-encoding']?.contains('chunked') ?? false) {
      return _decodeChunked(raw.sublist(headEnd + 4)) != null;
    }
    final length = int.tryParse(headers['content-length'] ?? '');
    if (length != null) return bodyLength >= length;
    return false;
  }

  /// Splits a raw HTTPS response into its status line and decoded body:
  /// chunked transfer encoding is de-framed and a gzip body (sent
  /// despite `Accept-Encoding: identity`) is inflated, so callers parse
  /// the payload the operator actually sent. Pure, for unit tests.
  static ({String statusLine, String body}) parseHttpsResponse(
      List<int> raw) {
    final headEnd = _headerEnd(raw);
    if (headEnd == -1) {
      final text = utf8.decode(raw, allowMalformed: true);
      return (statusLine: text.split('\r\n').first, body: '');
    }
    final head = utf8.decode(raw.sublist(0, headEnd), allowMalformed: true);
    final statusLine = head.split('\r\n').first;
    final headers = _parseHeaders(raw, headEnd);
    var bodyBytes = raw.sublist(headEnd + 4);
    if (headers['transfer-encoding']?.contains('chunked') ?? false) {
      bodyBytes = _decodeChunked(bodyBytes) ?? bodyBytes;
    } else {
      final length = int.tryParse(headers['content-length'] ?? '');
      if (length != null && bodyBytes.length > length) {
        bodyBytes = bodyBytes.sublist(0, length);
      }
    }
    if (headers['content-encoding']?.contains('gzip') ?? false) {
      try {
        bodyBytes = GZipCodec().decode(bodyBytes);
      } catch (_) {
        // Not actually gzip: fall through with the raw bytes; the
        // caller's parser rejects them and the endpoint counts failed.
      }
    }
    return (
      statusLine: statusLine,
      body: utf8.decode(bodyBytes, allowMalformed: true),
    );
  }

  /// Index of the `\r\n\r\n` header terminator in [raw], or -1.
  static int _headerEnd(List<int> raw) {
    for (var i = 0; i + 3 < raw.length; i++) {
      if (raw[i] == 13 && raw[i + 1] == 10 && raw[i + 2] == 13 && raw[i + 3] == 10) {
        return i;
      }
    }
    return -1;
  }

  /// Lower-cased response headers (first value wins) from the header
  /// block ending at [headEnd].
  static Map<String, String> _parseHeaders(List<int> raw, int headEnd) {
    final head = utf8.decode(raw.sublist(0, headEnd), allowMalformed: true);
    final headers = <String, String>{};
    for (final line in head.split('\r\n').skip(1)) {
      final i = line.indexOf(':');
      if (i <= 0) continue;
      headers.putIfAbsent(line.substring(0, i).trim().toLowerCase(),
          () => line.substring(i + 1).trim().toLowerCase());
    }
    return headers;
  }

  /// De-frames a chunked body, or null when the terminal chunk has not
  /// arrived yet (the caller keeps reading). Chunk extensions and
  /// trailers are tolerated.
  static List<int>? _decodeChunked(List<int> raw) {
    final out = BytesBuilder();
    var at = 0;
    while (true) {
      final lineEnd = _crlfAt(raw, at);
      if (lineEnd == -1) return null;
      final sizeText = utf8
          .decode(raw.sublist(at, lineEnd), allowMalformed: true)
          .split(';')
          .first
          .trim();
      final size = int.tryParse(sizeText, radix: 16);
      if (size == null) return null;
      final start = lineEnd + 2;
      if (size == 0) return out.takeBytes();
      if (raw.length < start + size + 2) return null;
      out.add(raw.sublist(start, start + size));
      at = start + size + 2; // chunk + trailing CRLF
    }
  }

  static int _crlfAt(List<int> raw, int from) {
    for (var i = from; i + 1 < raw.length; i++) {
      if (raw[i] == 13 && raw[i + 1] == 10) return i;
    }
    return -1;
  }

  /// Fast SOCKS5 greeting check: true when the listener completes a
  /// method-selection handshake — not merely accepts TCP. A half-open or
  /// wedged listener passes a bare connect test and then publishes a tunnel
  /// that carries nothing.
  static Future<bool> handshake({
    String host = '127.0.0.1',
    int port = 1819,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    Socket? socket;
    StreamIterator<List<int>>? iter;
    final sw = Stopwatch()..start();
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      socket.add(Uint8List.fromList([0x05, 0x01, 0x00]));
      await socket.flush().timeout(_remaining(sw, timeout));
      // Accumulate the 2 greeting bytes (Phase 5.5): TCP may deliver
      // them one per chunk, and reading only the first chunk reported a
      // healthy listener as dead.
      iter = StreamIterator<List<int>>(socket);
      final data = <int>[];
      while (data.length < 2) {
        if (!await iter.moveNext().timeout(_remaining(sw, timeout))) {
          return false;
        }
        data.addAll(iter.current);
      }
      return data[0] == 0x05 && data[1] == 0x00;
    } catch (_) {
      // Expected outcome, not a swallowed bug: a refused/timed-out
      // greeting *is* the measurement (false = not ready), and the hop
      // poller calls this twice a second while a hop starts.
      return false;
    } finally {
      await iter?.cancel();
      socket?.destroy();
    }
  }

  /// One `key=value` per line, which is what a Cloudflare trace is. Everything
  /// around the two lines we need is tolerated: a proxy may append its own
  /// lines, and an anonymised exit reports `loc=XX`.
  static Map<String, String> parseTrace(String body) {
    final map = <String, String>{};
    for (final line in body.split(RegExp(r'\r?\n'))) {
      final i = line.indexOf('=');
      if (i > 0) map[line.substring(0, i)] = line.substring(i + 1);
    }
    return map;
  }
}

/// Verdict of comparing the device path's egress against the tunnel's.
///
/// The SOCKS probe ([SocksProbe.exitInfo]) only ever proves the *listener*
/// exits where the UI says. The device path (TUN adapter + routes, or the
/// system proxy) is a separate mechanism that can fail independently —
/// a default route that loses the metric race, a proxy write that never
/// landed — while every SOCKS probe stays green. This is the comparison
/// that closes that gap: device traffic must demonstrably leave through
/// the tunnel before "connected" is claimed.
enum EgressVerdict {
  /// Device egress == tunnel exit: the same exit the UI displays.
  verified,

  /// Device egress is not the raw line address (tunneled), but differs
  /// from the probed exit — an exit pool (Tor circuits, anycast) handing
  /// out more than one address. Protected, worth a log line.
  ///
  /// Retained for compatibility: [EgressCheck.evaluate] no longer
  /// returns it — differing from a possibly stale raw address is not
  /// proof of tunneling, so that case is [EgressVerdict.unknown] now.
  tunneled,

  /// Device egress == the raw line address: traffic bypasses the tunnel.
  leaked,

  /// No probe could run at all — nothing was measured. Not a leak and
  /// not a verification: the tunnel stays up with an explicit
  /// "unverified" state instead of being torn down for a measurement
  /// failure (the v1.9.0 gate killed healthy tunnels this way when DNS
  /// answered WSANO_DATA on a filtered line).
  probeFailed,

  /// Not enough measurements to tell. Unverified capture must not be
  /// published as connected.
  unknown,
}

/// The outcome of [SocksProbe.deviceExitDetailed]: the measured egress
/// when a probe answered, plus one line per probe tried, in order —
/// what the Diagnostics log shows when nothing could be measured.
class DeviceEgressResult {
  const DeviceEgressResult({
    this.ip,
    this.country = '',
    this.pingMs,
    this.attempts = const [],
    this.probeUrl,
  });

  final String? ip;
  final String country;
  final int? pingMs;
  final List<String> attempts;

  /// The probe URL that produced [ip], or null when no probe answered.
  /// The engine needs it: a reading taken via a target that is routed
  /// out of the tunnel (a bypass route for the probe's own address)
  /// proves nothing about the tunnel, so the target has to travel with
  /// the measurement.
  final String? probeUrl;
}

class EgressCheck {
  /// [deviceIp] is the egress measured on the device path itself
  /// ([SocksProbe.deviceExit]); [tunnelIp] the exit measured through the
  /// device-traffic SOCKS listener ([SocksProbe.exitInfo] on the device
  /// port); [rawIp] the line's own address measured *before* any capture
  /// was installed ([SocksProbe.rawInfo]). Either reference may be null
  /// when its lookup failed.
  static EgressVerdict evaluate({
    required String deviceIp,
    String? tunnelIp,
    String? rawIp,
  }) {
    final device = deviceIp.trim();
    if (device.isEmpty) return EgressVerdict.unknown;
    final raw = (rawIp ?? '').trim();
    final tunnel = (tunnelIp ?? '').trim();
    // Addresses of different families cannot be compared: a v6 device
    // egress next to v4 tunnel/raw references proves nothing either way
    // (a v6 leak must be judged against a v6 reference, not a v4 one).
    final deviceV6 = device.contains(':');
    bool sameFamily(String ref) =>
        ref.isEmpty || ref.contains(':') == deviceV6;
    // A device egress equal to the line's own address is a leak even when
    // it also equals the probed exit (that only happens when the "tunnel"
    // itself exits via the user's address, which no Windows Aether mode
    // does) — so the leak test runs first.
    if (raw.isNotEmpty && sameFamily(raw) && device == raw) {
      return EgressVerdict.leaked;
    }
    if (tunnel.isNotEmpty && sameFamily(tunnel) && device == tunnel) {
      return EgressVerdict.verified;
    }
    // A device egress that merely differs from the raw line address
    // proves nothing: the raw address was measured once, before capture,
    // and an ISP/CGNAT reassignment reads as "protected". Only an exact
    // match with the tunnel exit counts as tunneled; anything else is
    // unknown — the tunnel stays up, but unverified.
    return EgressVerdict.unknown;
  }

  /// True when the device path is proven to leave through the tunnel.
  static bool ok(EgressVerdict v) =>
      v == EgressVerdict.verified || v == EgressVerdict.tunneled;
}

/// One outcome of the egress gate's keep/teardown decision. Only a
/// proven leak under `enforce` tears the tunnel down; every other
/// outcome keeps it up (verified, or unverified with an explicit state).
enum EgressGateOutcome {
  /// Gate disabled by remote config: capture unverified, tunnel kept.
  gateOff,

  /// No probe could run at all: a measurement failure, not a leak.
  probeFailed,

  /// Proven leak, but the gate is warn-only: tunnel kept, loudly.
  warnLeak,

  /// Proven leak under enforce: tear the tunnel down (proxy fallback).
  teardownLeak,

  /// Measured but inconclusive (e.g. a v6 egress next to v4 references).
  unverified,

  /// Device egress == tunnel exit: capture proven.
  verified,
}

/// The egress gate's decision, as a pure value.
class EgressGateDecision {
  const EgressGateDecision({
    required this.outcome,
    required this.verdict,
    required this.egressState,
    this.tunFail,
  });

  final EgressGateOutcome outcome;

  /// The [EgressCheck] verdict the decision rests on ([EgressVerdict.unknown]
  /// when nothing was measured).
  final EgressVerdict verdict;

  /// The `egressState` string the engine publishes ('' when the tunnel is
  /// torn down — the fallback publishes its own state instead).
  final String egressState;

  /// Set only for [EgressGateOutcome.teardownLeak]: the failure the engine
  /// logs and hands to the proxy fallback.
  final String? tunFail;

  /// False only for [EgressGateOutcome.teardownLeak].
  bool get keepTunnel => outcome != EgressGateOutcome.teardownLeak;
}

/// The egress gate's keep/teardown table, extracted from the Windows
/// engine's device-VPN path so it is unit-testable without a TUN adapter:
/// the engine still owns the probing and the teardown itself, this only
/// answers "given these measurements and this gate mode, what happens?".
class EgressGate {
  /// Second-opinion policy for a teardown verdict.
  ///
  /// A single leaky reading never tears the tunnel down on its own: the
  /// probe may have raced the routes settling, or its target may have
  /// been routed out of the tunnel by a bypass. The engine re-measures
  /// after a short delay and this decides which reading governs: a leak
  /// that reproduces on the second, independent measurement is a proven,
  /// repeatable leak and the tunnel goes down; any other second reading
  /// governs instead, so the tunnel stays up — verified, or unverified
  /// when the second measurement could not prove anything either.
  /// A first reading that is not a teardown needs no confirmation and
  /// stands as decided.
  static EgressGateDecision confirmLeak(
    EgressGateDecision first,
    EgressGateDecision confirmation,
  ) {
    if (first.outcome != EgressGateOutcome.teardownLeak) return first;
    return confirmation;
  }
  static EgressGateDecision decide({
    required GateMode mode,
    String? deviceIp,
    String? tunnelIp,
    String? rawIp,
  }) {
    if (mode == GateMode.off) {
      return const EgressGateDecision(
        outcome: EgressGateOutcome.gateOff,
        verdict: EgressVerdict.unknown,
        egressState: 'unverified: gate off (remote config)',
      );
    }
    final device = (deviceIp ?? '').trim();
    if (device.isEmpty) {
      return const EgressGateDecision(
        outcome: EgressGateOutcome.probeFailed,
        verdict: EgressVerdict.probeFailed,
        egressState: 'unverified: all egress probes failed',
      );
    }
    final verdict = EgressCheck.evaluate(
        deviceIp: device, tunnelIp: tunnelIp, rawIp: rawIp);
    if (verdict == EgressVerdict.leaked) {
      if (mode == GateMode.warn) {
        return const EgressGateDecision(
          outcome: EgressGateOutcome.warnLeak,
          verdict: EgressVerdict.leaked,
          egressState: 'unverified: leak suspected (warn-only)',
        );
      }
      return EgressGateDecision(
        outcome: EgressGateOutcome.teardownLeak,
        verdict: EgressVerdict.leaked,
        egressState: '',
        tunFail: 'device traffic bypasses the tunnel '
            '(egress $device is the raw line address)',
      );
    }
    if (!EgressCheck.ok(verdict)) {
      return EgressGateDecision(
        outcome: EgressGateOutcome.unverified,
        verdict: verdict,
        egressState:
            'unverified: egress could not be verified (egress $device)',
      );
    }
    return EgressGateDecision(
      outcome: EgressGateOutcome.verified,
      verdict: verdict,
      egressState: 'verified ($verdict)',
    );
  }
}
