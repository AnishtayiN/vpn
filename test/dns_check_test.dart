import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/services/socks_probe.dart';

/// The 2026-12-08 field case: the tunnel was up and the egress gate said
/// "verified", yet no site opened — the adapter DNS was HEV mapdns
/// (198.18.0.2) and it answers with fake IPs in 240.0.0.0/4, which the
/// Windows resolver will not use (`ping google.com` → "could not find
/// host" while `nslookup` — which bypasses the DNS cache — answered).
/// A DNS answer is only usable when it names a real, routable address.
void main() {
  group('fake-IP detection', () {
    test('the mapdns range is fake', () {
      expect(SocksProbe.isFakeIpAddress('240.0.0.19'), isTrue);
      expect(SocksProbe.isFakeIpAddress('240.0.0.0'), isTrue);
      expect(SocksProbe.isFakeIpAddress('255.255.255.255'), isTrue);
    });

    test('real answers are not fake', () {
      expect(SocksProbe.isFakeIpAddress('192.178.183.102'), isFalse);
      expect(SocksProbe.isFakeIpAddress('142.251.110.102'), isFalse);
      expect(SocksProbe.isFakeIpAddress('1.1.1.1'), isFalse);
      expect(SocksProbe.isFakeIpAddress('239.255.255.255'), isFalse);
    });

    test('garbage is not fake, just invalid', () {
      expect(SocksProbe.isFakeIpAddress('not-an-ip'), isFalse);
      expect(SocksProbe.isFakeIpAddress(''), isFalse);
      expect(SocksProbe.isFakeIpAddress('0.0.0.0'), isFalse);
    });
  });

  group('usable DNS answers', () {
    test('a real public IPv4 counts', () {
      expect(SocksProbe.isUsableAddress('142.251.110.102'), isTrue);
      expect(SocksProbe.isUsableAddress('192.178.183.102'), isTrue);
      expect(SocksProbe.isUsableAddress('1.1.1.1'), isTrue);
    });

    test('a real global IPv6 counts', () {
      expect(SocksProbe.isUsableAddress('2a00:1450:4001:c17::65'), isTrue);
    });

    test('fake, private, loopback and reserved answers do not count', () {
      expect(SocksProbe.isUsableAddress('240.0.0.19'), isFalse);
      expect(SocksProbe.isUsableAddress('10.0.0.1'), isFalse);
      expect(SocksProbe.isUsableAddress('172.16.0.1'), isFalse);
      expect(SocksProbe.isUsableAddress('192.168.1.1'), isFalse);
      expect(SocksProbe.isUsableAddress('127.0.0.1'), isFalse);
      expect(SocksProbe.isUsableAddress('0.0.0.0'), isFalse);
      expect(SocksProbe.isUsableAddress('169.254.1.1'), isFalse);
      // The tunnel's own benchmarking range is never a real web answer.
      expect(SocksProbe.isUsableAddress('198.18.0.2'), isFalse);
      expect(SocksProbe.isUsableAddress('198.18.0.1'), isFalse);
    });

    test('non-global IPv6 does not count', () {
      expect(SocksProbe.isUsableAddress('::1'), isFalse);
      expect(SocksProbe.isUsableAddress('fe80::1'), isFalse);
      expect(SocksProbe.isUsableAddress('fc00::1'), isFalse);
    });

    test('garbage does not count', () {
      expect(SocksProbe.isUsableAddress('not-an-ip'), isFalse);
      expect(SocksProbe.isUsableAddress(''), isFalse);
    });

    test('one usable answer in the list is enough', () {
      expect(SocksProbe.hasUsableAnswer(['240.0.0.19']), isFalse);
      expect(SocksProbe.hasUsableAnswer(['240.0.0.19', '142.251.110.102']),
          isTrue);
      expect(SocksProbe.hasUsableAnswer(const []), isFalse);
      expect(SocksProbe.hasUsableAnswer(['10.0.0.1']), isFalse);
    });
  });
}
