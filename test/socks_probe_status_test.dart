import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/services/socks_probe.dart';

void main() {
  group('Phase 2.2 fail-closed probe status', () {
    test('only 200/204 count as proof', () {
      expect(SocksProbe.isSuccessStatusLine('HTTP/1.1 200 OK'), isTrue);
      expect(SocksProbe.isSuccessStatusLine('HTTP/1.0 204 No Content'),
          isTrue);
    });
    test('redirects (captive portal) never count', () {
      expect(SocksProbe.isSuccessStatusLine('HTTP/1.1 301 Moved'), isFalse);
      expect(SocksProbe.isSuccessStatusLine('HTTP/1.1 302 Found'), isFalse);
      expect(SocksProbe.isSuccessStatusLine('HTTP/1.1 403 Forbidden'),
          isFalse);
      expect(SocksProbe.isSuccessStatusLine('garbage'), isFalse);
      // A status line merely containing 200 elsewhere must not pass.
      expect(SocksProbe.isSuccessStatusLine('HTTP/1.1 404 200'), isFalse);
    });
  });

  test('a Cloudflare trace is read the way the leak check needs it', () {
    const body = 'fl=123abc\n'
        'h=www.cloudflare.com\n'
        'ip=5.22.10.7\n'
        'ts=1760000000.123\n'
        'loc=IR\n'
        'colo=FRA\n';
    final trace = SocksProbe.parseTrace(body);
    expect(trace['ip'], '5.22.10.7');
    // The same helper feeds the exit-country filter, which ignores the
    // anonymised markers rather than treating them as a country.
    expect(SocksProbe.countryCode(trace['loc']!), 'IR');
    expect(SocksProbe.countryCode('XX'), '');
    expect(SocksProbe.countryCode('T1'), '');
    expect(SocksProbe.parseTrace('nothing here')['ip'], isNull);
  });
}
