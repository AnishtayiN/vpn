import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/services/remote_config.dart';
import 'package:voidrauvpn/services/socks_probe.dart';

/// Tests for the egress-gate false-leak fix (field case 2026-12-08,
/// v1.9.3: the gate tore a healthy tunnel down with "device traffic
/// bypasses the tunnel (egress 5.121.4.53 is the raw line address)"
/// while the browser worked):
///
/// * the gate's own probe targets (1.1.1.1 / 1.0.0.1) must never be
///   bypassed out of the tunnel — a bypassed probe reads its own
///   measurement as a leak;
/// * a single leaky reading must be confirmed by a second, independent
///   measurement before the tunnel is torn down;
/// * the result must record which probe answered, so the engine can
///   check whether that probe actually rode the tunnel.
void main() {
  group('SocksProbe.isEgressProbeTargetIp', () {
    test('the gate measurement targets are protected', () {
      expect(SocksProbe.isEgressProbeTargetIp('1.1.1.1'), isTrue);
      expect(SocksProbe.isEgressProbeTargetIp('1.0.0.1'), isTrue);
      expect(SocksProbe.isEgressProbeTargetIp('2606:4700:4700::1111'),
          isTrue);
    });

    test('ordinary upstreams are not protected', () {
      expect(SocksProbe.isEgressProbeTargetIp('8.8.8.8'), isFalse);
      expect(SocksProbe.isEgressProbeTargetIp('162.159.193.5'), isFalse);
      expect(SocksProbe.isEgressProbeTargetIp('104.16.132.229'), isFalse);
      expect(SocksProbe.isEgressProbeTargetIp('198.18.0.1'), isFalse);
      expect(SocksProbe.isEgressProbeTargetIp('192.168.1.1'), isFalse);
      expect(SocksProbe.isEgressProbeTargetIp(''), isFalse);
    });

    test('whitespace around the address is tolerated', () {
      expect(SocksProbe.isEgressProbeTargetIp('  1.1.1.1  '), isTrue);
    });
  });

  group('EgressGate.confirmLeak', () {
    EgressGateDecision leak() => EgressGate.decide(
          mode: GateMode.enforce,
          deviceIp: '198.51.100.9',
          tunnelIp: '203.0.113.7',
          rawIp: '198.51.100.9',
        );
    EgressGateDecision verified() => EgressGate.decide(
          mode: GateMode.enforce,
          deviceIp: '203.0.113.7',
          tunnelIp: '203.0.113.7',
          rawIp: '198.51.100.9',
        );
    EgressGateDecision inconclusive() => EgressGate.decide(
          mode: GateMode.enforce,
          deviceIp: '203.0.113.8',
          tunnelIp: '203.0.113.7',
          rawIp: '198.51.100.9',
        );
    EgressGateDecision failed() => EgressGate.decide(
          mode: GateMode.enforce,
          deviceIp: null,
          tunnelIp: '203.0.113.7',
          rawIp: '198.51.100.9',
        );

    test('a leak confirmed by a second leak tears the tunnel down', () {
      final d = EgressGate.confirmLeak(leak(), leak());
      expect(d.outcome, EgressGateOutcome.teardownLeak);
      expect(d.keepTunnel, isFalse);
    });

    test('a leak NOT confirmed by the second reading keeps the tunnel', () {
      // Second reading verified: the first was a race, not a leak.
      final d = EgressGate.confirmLeak(leak(), verified());
      expect(d.outcome, EgressGateOutcome.verified);
      expect(d.keepTunnel, isTrue);
    });

    test('an inconclusive second reading keeps the tunnel, unverified', () {
      final d = EgressGate.confirmLeak(leak(), inconclusive());
      expect(d.outcome, EgressGateOutcome.unverified);
      expect(d.keepTunnel, isTrue);
    });

    test('a failed second measurement keeps the tunnel, unverified', () {
      // Nothing could be measured the second time: a measurement
      // failure, not a leak — the tunnel stays up (same rule as the
      // first reading).
      final d = EgressGate.confirmLeak(leak(), failed());
      expect(d.outcome, EgressGateOutcome.probeFailed);
      expect(d.keepTunnel, isTrue);
    });

    test('a non-leak first reading needs no confirmation', () {
      // The policy only governs teardown verdicts; anything else stands
      // as decided the first time — the very same decision object.
      final v = verified();
      expect(EgressGate.confirmLeak(v, leak()), same(v));
      expect(EgressGate.confirmLeak(v, leak()).outcome,
          EgressGateOutcome.verified);
      expect(EgressGate.confirmLeak(inconclusive(), leak()).outcome,
          EgressGateOutcome.unverified);
      expect(EgressGate.confirmLeak(failed(), leak()).outcome,
          EgressGateOutcome.probeFailed);
    });
  });

  group('DeviceEgressResult.probeUrl', () {
    test('the answering probe URL rides along with the result', () {
      const r = DeviceEgressResult(
        ip: '203.0.113.7',
        country: 'DE',
        pingMs: 42,
        probeUrl: 'https://1.1.1.1/cdn-cgi/trace',
        attempts: ['https://1.1.1.1/cdn-cgi/trace → 203.0.113.7 (DE)'],
      );
      expect(r.probeUrl, 'https://1.1.1.1/cdn-cgi/trace');
      expect(r.ip, '203.0.113.7');
    });

    test('no answer means no probe URL', () {
      const r = DeviceEgressResult(attempts: ['https://1.1.1.1/ → refused']);
      expect(r.probeUrl, isNull);
      expect(r.ip, isNull);
    });

    test('deviceExitDetailed records which probe answered', () async {
      // A loopback HTTP server answering a Cloudflare trace body. The
      // IPv6 literal may also be inserted (and may even answer first on
      // a machine with real v6 to Cloudflare), so the test asserts the
      // invariant, not which URL won: the recorded probeUrl is the URL
      // whose attempt line carries the returned address.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.write('fl=1\nip=203.0.113.7\nloc=DE\n');
        await req.response.close();
      });
      try {
        final r = await SocksProbe.deviceExitDetailed(
          probeUrls: ['http://127.0.0.1:${server.port}/cdn-cgi/trace'],
          timeout: const Duration(seconds: 3),
          attempts: 1,
        );
        expect(r.ip, isNotNull);
        expect(r.probeUrl, isNotNull);
        expect(
          r.attempts.any((a) =>
              a.startsWith('${r.probeUrl} → ') && a.contains(r.ip!)),
          isTrue,
        );
      } finally {
        await server.close(force: true);
      }
    });
  });
}
