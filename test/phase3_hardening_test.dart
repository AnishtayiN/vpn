import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voidrauvpn/services/cloudflare_api.dart';
import 'package:voidrauvpn/services/core_update.dart';
import 'package:voidrauvpn/services/license_service.dart';
import 'package:voidrauvpn/services/platform_engine.dart';
import 'package:voidrauvpn/services/socks_probe.dart';
import 'package:voidrauvpn/services/update_service.dart';
import 'package:voidrauvpn/services/windows_killswitch.dart';

/// Phase 3 (high-severity security & privacy) regression tests for the
/// pure/client logic. Native behaviour (Android blocking TUN, Windows
/// firewall ordering) is covered by the plan-level tests here plus
/// on-device verification.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('3.5 Cloudflare token template', () {
    test('minimal scopes: no Pages, no DNS, no zone scope', () {
      final url = CloudflareApi.tokenCreationUrl();
      final decoded = Uri.decodeComponent(url);
      expect(decoded, contains('workers_scripts'));
      expect(decoded, isNot(contains('"page"')));
      expect(decoded, isNot(contains('"dns"')));
      expect(url, isNot(contains('zoneId')));
    });

    test('compatibility date is a pinned constant, not today', () {
      expect(CloudflareApi.compatibilityDate,
          matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
      final now = DateTime.now().toUtc();
      final today =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      // Pinned in the past relative to any run after it was chosen; if
      // this ever equals today the constant was bumped without thought.
      expect(CloudflareApi.compatibilityDate, isNot(today));
    });
  });

  group('3.6 licence masking + transient classification', () {
    test('maskKey shows only the last segment', () {
      expect(
        LicenseService.maskKey('VDRV-AAAAAAAA-BBBBBBBB-CCCCCCCC-DDDDDDDD'),
        'VDRV-••••-••••-DDDDDDDD',
      );
      expect(LicenseService.maskKey('VDRV-AAAA-BBBB-CCCC'),
          'VDRV-••••-••••-CCCC');
      expect(LicenseService.maskKey(''), '');
      expect(LicenseService.maskKey(null), '');
    });

    test('429/5xx are transient, authoritative 4xx are not', () {
      expect(LicenseService.isTransientStatus(429), isTrue);
      expect(LicenseService.isTransientStatus(500), isTrue);
      expect(LicenseService.isTransientStatus(503), isTrue);
      expect(LicenseService.isTransientStatus(400), isFalse);
      expect(LicenseService.isTransientStatus(403), isFalse);
      expect(LicenseService.isTransientStatus(404), isFalse);
      expect(LicenseService.isTransientStatus(409), isFalse);
      expect(LicenseService.isTransientStatus(410), isFalse);
    });

    test('5xx/429 keep cached grace; authoritative 404 clears', () async {
      SharedPreferences.setMockInitialValues({});
      final lic = LicenseService.instance;
      final originalProvider = lic.deviceIdProvider;
      lic.deviceIdProvider = () async => 'dev-phase3-123';
      const key = 'VDRV-1111-2222-3333';
      try {
        final okClient = MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.queryParameters, isEmpty);
          return http.Response(
            jsonEncode({
              'ok': true,
              'plan': 'paid',
              'expiresAt': 1893456000,
              'maxUsers': 1,
              'sessionId': 'ses_p3',
              'sessionActive': true,
              'sessions': [
                {
                  'id': 'ses_p3',
                  'deviceId': 'dev-phase3-123',
                  'name': 'Test',
                  'platform': 'android',
                  'appVersion': '0.0.0',
                },
              ],
            }),
            200,
          );
        });
        expect(await lic.check(keyOverride: key, client: okClient), isTrue);
        expect(lic.isActive, isTrue);

        for (final status in [500, 502, 429]) {
          final failing = MockClient(
              (_) async => http.Response('{"ok":false}', status));
          expect(await lic.check(client: failing), isTrue,
              reason: 'status $status must grace, not lock out');
          expect(lic.key, key);
        }

        final invalid = MockClient((_) async => http.Response(
            jsonEncode({'ok': false, 'error': 'invalid'}), 404));
        expect(await lic.check(client: invalid), isFalse);
        expect(lic.lastError, 'invalid');
        expect(lic.key, isNull);
      } finally {
        lic.deviceIdProvider = originalProvider;
      }
    });
  });

  group('3.7 update filename sanitize', () {
    test('traversal, spaces and shell characters are stripped', () {
      expect(UpdateService.sanitizeAssetName('../../evil.exe'), 'evil.exe');
      expect(UpdateService.sanitizeAssetName(r'..\..\evil.apk'), 'evil.apk');
      expect(UpdateService.sanitizeAssetName('Voidrau VPN 1.9.apk'),
          'Voidrau_VPN_1.9.apk');
      expect(UpdateService.sanitizeAssetName('a&b;c.exe'), 'a_b_c.exe');
      expect(UpdateService.sanitizeAssetName('...hidden'), 'hidden');
      expect(UpdateService.sanitizeAssetName(''), 'update.bin');
      expect(UpdateService.sanitizeAssetName('..'), 'update.bin');
      expect(UpdateService.sanitizeAssetName('voidrau-1.9.4.apk'),
          'voidrau-1.9.4.apk');
    });
  });

  group('3.7 zip-slip guard', () {
    test('rejects absolute, drive, UNC and traversal entries', () {
      expect(CoreFileSet.isSafeArchivePath('/etc/passwd'), isFalse);
      expect(CoreFileSet.isSafeArchivePath(r'C:\Windows\evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath('C:/Windows/evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath(r'\\host\share\evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath('../evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath('pt/../../evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath(r'pt\..\..\evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath(''), isFalse);
      expect(CoreFileSet.isSafeArchivePath('.'), isFalse);
    });

    test('accepts plain relative core paths', () {
      expect(CoreFileSet.isSafeArchivePath('aether.exe'), isTrue);
      expect(CoreFileSet.isSafeArchivePath('pt/lyrebird.exe'), isTrue);
      expect(CoreFileSet.isSafeArchivePath('./xray.exe'), isTrue);
    });
  });

  group('3.3 kill-switch per-profile policies', () {
    const show = '''
Domain Profile Settings:
----------------------------------------------------------------------
State                                 ON
Firewall Policy                       BlockInbound,AllowOutbound

Private Profile Settings:
----------------------------------------------------------------------
State                                 ON
Firewall Policy                       AllowInbound,AllowOutbound

Public Profile Settings:
----------------------------------------------------------------------
State                                 ON
Firewall Policy                       BlockInbound,BlockOutbound
''';

    test('parses each profile separately', () {
      expect(KillSwitchPlan.parseFirewallPolicies(show), {
        'domainprofile': 'blockinbound,allowoutbound',
        'privateprofile': 'allowinbound,allowoutbound',
        'publicprofile': 'blockinbound,blockoutbound',
      });
    });

    test('disengage restores per profile, then deletes rules', () {
      final cmds = KillSwitchPlan.disengageCommandsForPolicies(
        policies: KillSwitchPlan.parseFirewallPolicies(show),
        ruleCount: 1,
      );
      expect(cmds[0], [
        'advfirewall', 'set', 'domainprofile', 'firewallpolicy',
        'blockinbound,allowoutbound',
      ]);
      expect(cmds[1][2], 'privateprofile');
      expect(cmds[1][4], 'allowinbound,allowoutbound');
      expect(cmds[2][2], 'publicprofile');
      expect(cmds.where((c) => c.contains('delete')).length, 4);
    });

    test('unparseable output yields no guessed policies', () {
      expect(KillSwitchPlan.parseFirewallPolicies('garbage'), isEmpty);
    });
  });

  group('3.7 DoH answer parsing (Xray-Windows bypass)', () {
    test('extracts A records only', () {
      final body = jsonEncode({
        'Status': 0,
        'Answer': [
          {'name': 'w.example', 'type': 5, 'data': 'cdn.example.'},
          {'name': 'cdn.example', 'type': 1, 'data': '203.0.113.7'},
          {'name': 'cdn.example', 'type': 1, 'data': '203.0.113.8'},
          {'name': 'cdn.example', 'type': 28, 'data': '2606:4700::1'},
          {'name': 'cdn.example', 'type': 1, 'data': '999.1.1.1'},
        ],
      });
      expect(WindowsEngine.parseDohIpv4(body),
          ['203.0.113.7', '203.0.113.8']);
      expect(WindowsEngine.parseDohIpv4('not json'), isEmpty);
      expect(WindowsEngine.parseDohIpv4('{"Answer":[]}'), isEmpty);
    });
  });

  group('residual https-only probes', () {
    test('proveDevice targets are all https', () {
      expect(SocksProbe.proveDeviceUrls, isNotEmpty);
      for (final url in SocksProbe.proveDeviceUrls) {
        expect(url, startsWith('https://'), reason: url);
      }
    });

    test('plain-http probe URLs are rejected', () {
      expect(SocksProbe.isAllowedProbeUrl('https://1.1.1.1/cdn-cgi/trace'),
          isTrue);
      expect(SocksProbe.isAllowedProbeUrl('http://1.1.1.1/cdn-cgi/trace'),
          isFalse);
      expect(SocksProbe.isAllowedProbeUrl('not a url'), isFalse);
    });
  });
}
