import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voidrauvpn/data/jalali.dart';
import 'package:voidrauvpn/l10n/strings.dart';
import 'package:voidrauvpn/models/settings.dart';
import 'package:voidrauvpn/services/app_log.dart';
import 'package:voidrauvpn/services/chain_proxy.dart';
import 'package:voidrauvpn/services/country_ping.dart';
import 'package:voidrauvpn/services/elevated_handshake.dart';
import 'package:voidrauvpn/services/exit_pin.dart';
import 'package:voidrauvpn/services/proxy_uri.dart';
import 'package:voidrauvpn/services/socks_probe.dart';
import 'package:voidrauvpn/services/speed.dart';
import 'package:voidrauvpn/services/split.dart';
import 'package:voidrauvpn/services/update_service.dart';
import 'package:voidrauvpn/services/vpn_controller.dart';
import 'package:voidrauvpn/services/warp.dart';
import 'package:voidrauvpn/services/windows_proxy.dart';
import 'package:voidrauvpn/services/windows_tun.dart';

/// Phase 5 correctness regressions (items 1–14, 19, 20).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. proxy URI parsing', () {
    test('WireGuard key with base64 / + = in userinfo survives', () {
      const key = 'ab/cd+ef/gh+ij/kl+mn/op+qr/st+uv/wx+yz0123=';
      final p = ProxyUri.parse(
        'wireguard://$key@example.com:51820'
        '?publickey=AB/CD+EF=&address=10.0.0.2/32#wg',
      );
      expect(p.protocol, 'wireguard');
      expect(p.server, 'example.com');
      expect(p.port, 51820);
      expect(p['privateKey'], key);
      expect(p['publickey'], 'AB/CD+EF=');
    });

    test('shadowsocks base64 userinfo with / and = survives', () {
      // base64("aes-256-gcm:p@ss/w0rd=")
      final p = ProxyUri.parse(
        'ss://YWVzLTI1Ni1nY206cEBzcy93MHJkPQ==@example.com:8388#ss',
      );
      expect(p.server, 'example.com');
      expect(p.port, 8388);
      expect(p['method'], 'aes-256-gcm');
      expect(p['password'], 'p@ss/w0rd=');
    });

    test('vmess port 0 / non-numeric / out of range is rejected', () {
      for (final port in ['0', 'notaport', '70000', '-1']) {
        final json = jsonEncode({
          'add': 'example.com',
          'port': port,
          'id': '11111111-2222-4333-8444-555555555555',
        });
        expect(
          () => ProxyUri.parse('vmess://${base64Encode(utf8.encode(json))}'),
          throwsA(isA<FormatException>()),
          reason: 'port $port',
        );
      }
    });

    test('vmess aid and scy are carried into the outbound', () {
      final json = jsonEncode({
        'add': 'example.com',
        'port': '443',
        'id': '11111111-2222-4333-8444-555555555555',
        'aid': '64',
        'scy': 'chacha20-poly1305',
        'net': 'tcp',
        'tls': '',
      });
      final link = 'vmess://${base64Encode(utf8.encode(json))}';
      final p = ProxyUri.parse(link);
      expect(p['aid'], '64');
      expect(p['scy'], 'chacha20-poly1305');
      final outbound = chainProxyOutbound(link);
      final settings = outbound['settings'] as Map<String, dynamic>;
      expect(settings['alterId'], 64);
      expect(settings['security'], 'chacha20-poly1305');
    });

    test('vmess with an unknown cipher fails by name', () {
      final json = jsonEncode({
        'add': 'example.com',
        'port': '443',
        'id': '11111111-2222-4333-8444-555555555555',
        'scy': 'rot13',
      });
      final link = 'vmess://${base64Encode(utf8.encode(json))}';
      expect(() => chainProxyOutbound(link),
          throwsA(isA<FormatException>()));
    });
  });

  group('2. Jalali breaks algorithm', () {
    // Known Nowruz (1 Farvardin) Gregorian dates, 1400–1410.
    const nowruz = <int, List<int>>{
      1400: [2021, 3, 21],
      1401: [2022, 3, 21],
      1402: [2023, 3, 21],
      1403: [2024, 3, 20],
      1404: [2025, 3, 21],
      1405: [2026, 3, 21],
      1406: [2027, 3, 21],
      1407: [2028, 3, 20],
      1408: [2029, 3, 20],
      1409: [2030, 3, 21],
      1410: [2031, 3, 21],
    };
    test('Nowruz 1400-1410 lands on 1 Farvardin', () {
      nowruz.forEach((jy, g) {
        final j = JalaliDate.fromDateTime(DateTime(g[0], g[1], g[2]));
        expect(j.format(), '$jy/01/01', reason: 'Nowruz $jy');
      });
    });

    test('1403 and 1408 are leap; the day before Nowruz 1404 is 30 Esfand',
        () {
      expect(JalaliDate.isLeapYear(1403), isTrue);
      expect(JalaliDate.isLeapYear(1404), isFalse);
      expect(JalaliDate.isLeapYear(1408), isTrue);
      final j = JalaliDate.fromDateTime(DateTime(2025, 3, 20));
      expect(j.format(), '1403/12/30');
    });
  });

  group('3. rate meter single source', () {
    test('a source change re-baselines instead of zeroing the graph', () {
      final meter = RateMeter();
      final t0 = DateTime(2026, 1, 1);
      meter.update(0, 0, at: t0, source: 'core-stats');
      meter.update(10000, 5000,
          at: t0.add(const Duration(seconds: 5)), source: 'core-stats');
      expect(meter.downBytesPerSec, greaterThan(0));
      final before = meter.downBytesPerSec;
      // The other domain counts from a different origin (much smaller):
      // this must not read as "counter went backwards".
      meter.update(100, 50,
          at: t0.add(const Duration(seconds: 7)),
          source: 'bridge-counters');
      expect(meter.downBytesPerSec, before);
      meter.update(20100, 10050,
          at: t0.add(const Duration(seconds: 12)),
          source: 'bridge-counters');
      expect(meter.downBytesPerSec, greaterThan(0));
    });
  });

  group('4. copyWithProtocol field copy', () {
    test('hydrated chain links and fields survive; lists are independent',
        () {
      final settings = VpnSettings(
        protocol: Protocol.wg,
        endpoint: '1.2.3.4:443',
        routeDirect: ['example.com'],
        xrayChainProxies: const [
          ChainProxy(
            id: 'a',
            name: 'x',
            link: 'vless://uuid@example.com:443',
            protocol: 'vless',
            server: 'example.com',
            port: 443,
          ),
        ],
        xrayChainExitId: 'a',
      );
      final copy = settings.copyWithProtocol(Protocol.masque);
      expect(copy.protocol, Protocol.masque);
      expect(copy.endpoint, '1.2.3.4:443');
      expect(copy.xrayChainProxies.single.link,
          'vless://uuid@example.com:443');
      expect(copy.xrayChainExitId, 'a');
      copy.routeDirect.add('other.example');
      copy.xrayChainProxies.clear();
      expect(settings.routeDirect, ['example.com']);
      expect(settings.xrayChainProxies.length, 1);
      expect(settings.protocol, Protocol.wg);
    });
  });

  group('5/6/7. SOCKS probe', () {
    test('handshake accumulates greeting bytes split across chunks',
        () async {
      final server = await _FakeSocks.start(splitGreeting: true);
      addTearDown(server.close);
      expect(
        await SocksProbe.handshake(
          port: server.port,
          timeout: const Duration(seconds: 2),
        ),
        isTrue,
      );
    });

    test('trace body is complete only with both ip= and loc=', () {
      expect(SocksProbe.traceBodyComplete('ip=1.2.3.4\n'), isFalse);
      expect(SocksProbe.traceBodyComplete('loc=DE\n'), isFalse);
      expect(
          SocksProbe.traceBodyComplete('ip=1.2.3.4\nloc=DE\n'), isTrue);
      // Not a trace at all: other probe targets end at the first bytes.
      expect(SocksProbe.traceBodyComplete('success'), isTrue);
    });

    test('httpGet waits for loc= when the trace arrives in two chunks',
        () async {
      final server = await _FakeSocks.start(chunkedTrace: true);
      addTearDown(server.close);
      final r = await SocksProbe.httpGet(
        'www.cloudflare.com',
        '/cdn-cgi/trace',
        port: server.port,
        timeout: const Duration(seconds: 5),
      );
      expect(r.body, contains('ip=1.2.3.4'));
      expect(r.body, contains('loc=DE'));
    });

    test('httpGet timeout is a total budget, not per read', () async {
      // Each stage answers after 300 ms: per-read timeouts of 500 ms
      // would happily succeed in ~900 ms; the total budget must not.
      final server = await _FakeSocks.start(
        stageDelay: const Duration(milliseconds: 300),
      );
      addTearDown(server.close);
      final sw = Stopwatch()..start();
      await expectLater(
        SocksProbe.httpGet(
          'www.cloudflare.com',
          '/cdn-cgi/trace',
          port: server.port,
          timeout: const Duration(milliseconds: 500),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(sw.elapsedMilliseconds, lessThan(900));
    });
  });

  group('8. release-notes pruning', () {
    test('keeps the 4 highest semvers, not the last inserted', () {
      final notes = {
        '1.9.0': 'a',
        '1.10.0': 'b',
        '1.8.0': 'c',
        '2.0.0-rc1': 'd',
        '1.9.1': 'e',
        '1.7.0': 'f',
      };
      final pruned = VpnController.pruneReleaseNotes(notes);
      expect(pruned.keys.toSet(), {'1.9.0', '1.9.1', '1.10.0', '2.0.0-rc1'});
    });

    test('compareVersions orders semver and prereleases', () {
      expect(UpdateService.compareVersions('1.10.0', '1.9.9'),
          greaterThan(0));
      expect(UpdateService.compareVersions('v1.9.0', '1.9.0'), 0);
      expect(UpdateService.compareVersions('2.0.0-rc1', '2.0.0'),
          lessThan(0));
      expect(UpdateService.compareVersions('1.8.0', '1.9.0'), lessThan(0));
    });
  });

  group('9. SplitRules exact prefix', () {
    test('a head that merely starts a known prefix is not a rule', () {
      // `c:` used to match `cidr:` by prefix and stay unspelled.
      expect(SplitRules.canonical('c:2001:db8::1'), 'ip:c:2001:db8::1');
      expect(SplitRules.canonical('cidr:2001:db8::/32'),
          'cidr:2001:db8::/32');
      expect(SplitRules.canonical('domain:example.com'),
          'domain:example.com');
      expect(SplitRules.canonical('2001:db8::1'), 'ip:2001:db8::1');
    });
  });

  group('10. hev logLevel whitelist', () {
    test('injection through logLevel cannot reach the YAML', () {
      final yaml = HevConfig.yaml(
        adapterName: 'Voidrau',
        mtu: 1400,
        socksPort: 1819,
        logLevel: 'info\n  evil: true',
      );
      expect(yaml, contains('log-level: info'));
      expect(yaml, isNot(contains('evil')));
    });

    test('the five Aether levels pass; anything else is info', () {
      for (final level in ['error', 'warn', 'info', 'debug', 'trace']) {
        expect(HevConfig.safeLogLevel(level), level);
      }
      expect(HevConfig.safeLogLevel('DEBUG'), 'debug');
      expect(HevConfig.safeLogLevel('verbose'), 'info');
      expect(HevConfig.safeLogLevel(''), 'info');
    });
  });

  group('11. exit-pin network kind', () {
    test('interface names classify; tunnel interfaces are ignored', () {
      expect(networkKindOfNames(['wlan0', 'tun0']), 'wifi');
      expect(networkKindOfNames(['rmnet_data0']), 'mobile');
      expect(networkKindOfNames(['Wi-Fi', 'Ethernet']), 'ethernet+wifi');
      expect(networkKindOfNames(['en0', 'pdp_ip0']), 'mobile+wifi');
      expect(networkKindOfNames(['utun3']), '');
      expect(networkKindOfNames([]), '');
    });
  });

  group('12. elevated handshake', () {
    test('ready path round-trips and signal/wait agree', () async {
      final dir = await Directory.systemTemp.createTemp('voidrau-elev');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/ready.txt');
      final args = ['${ElevatedHandshake.argPrefix}${file.path}'];
      expect(ElevatedHandshake.readyPathFromArgs(args), file.path);
      expect(ElevatedHandshake.readyPathFromArgs(const []), isNull);
      expect(
        await ElevatedHandshake.waitForReady(file,
            timeout: const Duration(milliseconds: 100)),
        isFalse,
      );
      ElevatedHandshake.signalReady(args);
      expect(await ElevatedHandshake.waitForReady(file), isTrue);
    });
  });

  group('13. pointsAt host aliases', () {
    test('localhost / scheme / IPv6 spellings match our listener', () {
      for (final server in [
        '127.0.0.1:1819',
        'localhost:1819',
        'LOCALHOST.:1819',
        'http://127.0.0.1:1819',
        'socks5://localhost:1819/',
        'http=localhost:1819;https=10.0.0.1:8080',
        '[::1]:1819',
        '0.0.0.0:1819',
        '127.000.000.001:01819',
      ]) {
        expect(WindowsSystemProxy.pointsAt(server, 1819), isTrue,
            reason: server);
      }
      expect(WindowsSystemProxy.pointsAt('localhost:7890', 1819), isFalse);
      expect(
          WindowsSystemProxy.pointsAt('example.com:1819', 1819), isFalse);
      expect(WindowsSystemProxy.pointsAt(null, 1819), isFalse);
    });
  });

  group('14. warp reserved + X25519', () {
    test('reserved must be exactly three bytes', () {
      expect(WarpAccount.validReserved([1, 2, 255]), [1, 2, 255]);
      expect(WarpAccount.validReserved([1, 2]), [0, 0, 0]);
      expect(WarpAccount.validReserved([1, 2, 256]), [0, 0, 0]);
      expect(WarpAccount.validReserved([1, 2, -1]), [0, 0, 0]);
      expect(WarpAccount.validReserved([1, 2, 3.5]), [0, 0, 0]);
      expect(WarpAccount.validReserved(['1', 2, 3]), [0, 0, 0]);
      expect(WarpAccount.validReserved(null), [0, 0, 0]);
      final account = WarpAccount.fromJson({
        'privateKey': 'k',
        'publicKey': 'p',
        'ipv6': '::1/128',
        'reserved': [9, 9],
      });
      expect(account?.reserved, [0, 0, 0]);
    });

    test('client_id accepts URL-safe base64 without padding', () {
      // [251, 255, 254] is "-__-" URL-safe, "+//+" standard.
      expect(WarpAccount.reservedFromClientId('-__-'), [251, 255, 254]);
      expect(WarpAccount.reservedFromClientId('+//+'), [251, 255, 254]);
      expect(WarpAccount.reservedFromClientId('!!'), [0, 0, 0]);
    });

    test('X25519 matches the RFC 7748 test vector', () {
      List<int> hex(String s) => [
            for (var i = 0; i < s.length; i += 2)
              int.parse(s.substring(i, i + 2), radix: 16),
          ];
      String toHex(List<int> bytes) =>
          bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      final out = X25519KeyPair.x25519(
        hex('a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4'),
        hex('e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c'),
      );
      expect(toHex(out),
          'c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552');
      expect(
        () => X25519KeyPair.x25519([1, 2, 3], List.filled(32, 0)),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('19. swallowed exceptions', () {
    tearDown(AppLog.resetForTest);

    test('AppLog routes to the sink and throttles repeats', () {
      final lines = <String>[];
      AppLog.sink = lines.add;
      AppLog.report('test.site', StateError('boom'));
      AppLog.report('test.site', StateError('boom again'));
      expect(lines.length, 1);
      expect(lines.single, contains('test.site'));
      expect(lines.single, contains('boom'));
    });

    test('persist refuses to drop chain credentials when secure storage '
        'fails', () async {
      SharedPreferences.setMockInitialValues({});
      final controller = VpnController();
      addTearDown(controller.dispose);
      controller.settings.xrayChainProxies = const [
        ChainProxy(
          id: 'a',
          name: 'x',
          link: 'vless://uuid@example.com:443',
          protocol: 'vless',
          server: 'example.com',
          port: 443,
        ),
      ];
      // No secure-storage platform in the test: the write fails, so the
      // stripped settings blob must NOT be written over the old one.
      await controller.persist();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('settings'), isNull);
      expect(controller.toast, isNotNull);
    });
  });

  group('20. country latency label + persist throttle', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('the label says HTTP round trip, not ICMP ping', () {
      expect(S('en').countryPingNote, contains('HTTP'));
      expect(S('en').countryPingNote, contains('not an ICMP ping'));
    });

    test('record updates memory every time but persists at most '
        'once per interval; flush forces the write', () async {
      final store = CountryPingStore();
      final t0 = DateTime.now();
      expect(await store.record('DE', 200, at: t0), isTrue);
      expect(
        await store.record('DE', 85,
            at: t0.add(const Duration(seconds: 20))),
        isFalse,
      );
      expect(store.of('DE')?.ms, 85);

      final reloaded = CountryPingStore();
      await reloaded.load();
      expect(reloaded.of('DE')?.ms, 200);

      await store.flush();
      final afterFlush = CountryPingStore();
      await afterFlush.load();
      expect(afterFlush.of('DE')?.ms, 85);
    });
  });
}

/// A minimal fake SOCKS5 listener for the probe tests: greeting, CONNECT
/// reply, then a canned HTTP response. Each client stage is answered
/// separately (the probe flushes and waits), so a per-socket step counter
/// is enough.
class _FakeSocks {
  _FakeSocks(this._server, this._sockets);

  final ServerSocket _server;
  final List<Socket> _sockets;

  int get port => _server.port;

  static Future<_FakeSocks> start({
    bool splitGreeting = false,
    bool chunkedTrace = false,
    Duration stageDelay = Duration.zero,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <Socket>[];
    server.listen((socket) {
      sockets.add(socket);
      var step = 0;
      socket.listen((_) async {
        step++;
        if (stageDelay > Duration.zero) {
          await Future<void>.delayed(stageDelay);
        }
        switch (step) {
          case 1: // greeting
            if (splitGreeting) {
              socket.add([0x05]);
              await socket.flush();
              await Future<void>.delayed(
                  const Duration(milliseconds: 120));
              socket.add([0x00]);
            } else {
              socket.add([0x05, 0x00]);
            }
          case 2: // CONNECT reply, BND.ADDR = 127.0.0.1:80
            socket.add([0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 80]);
          case 3: // HTTP response
            if (chunkedTrace) {
              socket.add(utf8.encode(
                'HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\n'
                'ip=1.2.3.4\n',
              ));
              await socket.flush();
              await Future<void>.delayed(
                  const Duration(milliseconds: 150));
              socket.add(utf8.encode('loc=DE\n'));
            } else {
              socket.add(utf8.encode(
                'HTTP/1.0 200 OK\r\n\r\nip=1.2.3.4\nloc=DE\n',
              ));
            }
            await socket.flush();
            await socket.close();
        }
      });
    });
    return _FakeSocks(server, sockets);
  }

  Future<void> close() async {
    for (final s in _sockets) {
      s.destroy();
    }
    await _server.close();
  }
}
