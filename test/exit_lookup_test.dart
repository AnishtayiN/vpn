import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/services/socks_probe.dart';

/// Regression tests for the v1.10.2 field case: connected and stable
/// through a Psiphon chain hop, stats live, but the exit IP/country card
/// stayed skeleton past 62 s. The lookup had two sequential chances
/// (Cloudflare trace, then ipapi.co), the JSON fallback was truncated by
/// an early body break, and a refused/hung endpoint ate the budget.
void main() {
  group('geoExit parsing', () {
    test('reads every provider key spelling', () {
      expect(
        SocksProbe.geoExit('{"ip":"5.22.10.7","country_code":"DE"}'),
        (ip: '5.22.10.7', country: 'DE'),
      );
      expect(
        SocksProbe.geoExit('{"ip":"5.22.10.7","country":"DE"}'),
        (ip: '5.22.10.7', country: 'DE'),
      );
      expect(
        SocksProbe.geoExit(
            '{"ipAddress":"5.22.10.7","countryCode":"de"}'),
        (ip: '5.22.10.7', country: 'DE'),
      );
    });

    test('a country name or anonymised marker never becomes a code', () {
      expect(
        SocksProbe.geoExit('{"ip":"5.22.10.7","country":"Germany"}'),
        (ip: '5.22.10.7', country: ''),
      );
      expect(SocksProbe.geoExit('{"ip":"5.22.10.7","country_code":"XX"}'),
          (ip: '5.22.10.7', country: ''));
    });

    test('garbage and empty answers parse to null', () {
      expect(SocksProbe.geoExit('not json'), isNull);
      expect(SocksProbe.geoExit('{"error":true}'), isNull);
      expect(SocksProbe.geoExit(''), isNull);
    });
  });

  group('HTTPS response framing', () {
    List<int> raw(String head, String body) =>
        utf8.encode('HTTP/1.1 200 OK\r\n$head\r\n\r\n$body');

    test('content-length body is complete only when whole', () {
      const body = '{"ip":"5.22.10.7","country_code":"DE"}';
      final whole = raw('Content-Length: ${body.length}', body);
      expect(SocksProbe.httpsResponseComplete(whole), isTrue);
      // First chunk only — the old code broke here for JSON answers
      // and decoded a truncated body.
      final partial = whole.sublist(0, whole.length - 10);
      expect(SocksProbe.httpsResponseComplete(partial), isFalse);
      expect(SocksProbe.parseHttpsResponse(whole).body, body);
    });

    test('chunked body is de-framed and needs its terminal chunk', () {
      const json = '{"ip":"5.22.10.7","country_code":"DE"}';
      final chunked = 'HTTP/1.1 200 OK\r\n'
          'Transfer-Encoding: chunked\r\n\r\n'
          '${json.length.toRadixString(16)}\r\n$json\r\n0\r\n\r\n';
      final bytes = utf8.encode(chunked);
      expect(SocksProbe.httpsResponseComplete(bytes), isTrue);
      expect(SocksProbe.parseHttpsResponse(bytes).body, json);
      final truncated = bytes.sublist(0, bytes.length - 5);
      expect(SocksProbe.httpsResponseComplete(truncated), isFalse);
    });

    test('status line survives for the failure log', () {
      final parsed = SocksProbe.parseHttpsResponse(
          utf8.encode('HTTP/1.1 429 Too Many Requests\r\n\r\n{}'));
      expect(parsed.statusLine, 'HTTP/1.1 429 Too Many Requests');
      expect(SocksProbe.isSuccessStatusLine(parsed.statusLine), isFalse);
    });
  });

  group('exitInfo race', () {
    test('a refused trace endpoint does not decide the card', () async {
      final exit = await SocksProbe.exitInfo(
        timeout: const Duration(seconds: 5),
        fetch: (endpoint, budget) async {
          if (endpoint.trace) {
            throw Exception('HTTPS probe status: HTTP/1.1 403 Forbidden');
          }
          if (endpoint.name == 'ipapi.co') {
            throw Exception('HTTPS probe status: HTTP/1.1 429');
          }
          return (
            body: '{"ip":"5.22.10.7","country_code":"DE"}',
            pingMs: 42,
          );
        },
      );
      expect(exit.ip, '5.22.10.7');
      expect(exit.country, 'DE');
    });

    test('a hung endpoint cannot eat the whole budget', () async {
      final sw = Stopwatch()..start();
      final exit = await SocksProbe.exitInfo(
        timeout: const Duration(seconds: 2),
        fetch: (endpoint, budget) {
          if (endpoint.name == 'www.cloudflare.com') {
            return Completer<({String body, int pingMs})>().future;
          }
          return Future.value((
            body: 'ip=5.22.10.7\nloc=DE\ncolo=FRA\n',
            pingMs: 10,
          ));
        },
      );
      expect(exit.country, 'DE');
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('partial answer is kept when no endpoint completes it', () async {
      final exit = await SocksProbe.exitInfo(
        timeout: const Duration(seconds: 5),
        fetch: (endpoint, budget) async {
          if (endpoint.trace) {
            return (body: 'ip=5.22.10.7\nloc=XX\n', pingMs: 10);
          }
          throw Exception('refused');
        },
      );
      expect(exit.ip, '5.22.10.7');
      expect(exit.country, '');
    });

    test('total failure names every endpoint reason', () async {
      await expectLater(
        SocksProbe.exitInfo(
          timeout: const Duration(seconds: 5),
          fetch: (endpoint, budget) async =>
              throw Exception('status 403 from ${endpoint.name}'),
        ),
        throwsA(predicate((e) =>
            '$e'.contains('www.cloudflare.com') &&
            '$e'.contains('ipapi.co') &&
            '$e'.contains('403'))),
      );
    });

    test('endpoints are independent operators, all HTTPS-shaped', () {
      final names = SocksProbe.exitEndpoints.map((e) => e.name).toSet();
      expect(names.length, SocksProbe.exitEndpoints.length);
      expect(names.length, greaterThanOrEqualTo(5));
      // The DNS-free IP-literal trace must stay in the race.
      expect(names, contains('1.1.1.1'));
    });
  });
}
