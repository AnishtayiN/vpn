import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/models/settings.dart';
import 'package:voidrauvpn/services/chain_proxy.dart';
import 'package:voidrauvpn/services/warp.dart';
import 'package:voidrauvpn/services/xray_engine.dart';

/// Phase 2.1: every config shape the app can generate must be structurally
/// sound (no JSON nulls, every outbound routed). When XRAY_MATRIX_DIR is
/// set (CI), the configs are also written there so the pinned xray binary
/// can validate them with `xray run -test`.
void main() {
  const uuid = '11111111-2222-4333-8444-555555555555';
  const account = WarpAccount(
    privateKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
    publicKey: 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=',
    ipv6: '2606:4700:d0::1/128',
    reserved: [0, 0, 0],
  );
  const chainLinks = <String, String>{
    'vless-ws':
        'vless://$uuid@example.com:443?type=ws&security=tls&path=%2F#x',
    'vless-reality':
        'vless://$uuid@example.com:443?type=tcp&security=reality'
            '&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=abcd#x',
    'vless-xhttp':
        'vless://$uuid@example.com:443?type=splithttp&security=tls&path=%2Fx#x',
    'trojan': 'trojan://secret@example.com:443?security=tls#x',
    'shadowsocks': 'ss://YWVzLTI1Ni1nY206c2VjcmV0@example.com:8388#x',
    'hysteria2-salamander':
        'hysteria2://secret@example.com:443?sni=example.com'
            '&obfs=salamander&obfs-password=obfspw&mport=20000-30000#x',
    'wireguard':
        'wireguard://AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
            '@203.0.113.7:51820?publickey='
            'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=&address=10.0.0.2/32#x',
  };

  Map<String, Map<String, dynamic>> matrix() {
    final out = <String, Map<String, dynamic>>{};
    for (final variant in XrayVariant.values) {
      out['worker-${variant.name}'] = XrayConfigBuilder.build(
        VpnSettings(
          xrayMode: XrayMode.worker,
          xrayVariant: variant,
          workerDomain: 'voidrau-abc.workers.dev',
          workerDeployed: true,
        ),
        workerUuid: uuid,
      );
      out['warp-${variant.name}'] = XrayConfigBuilder.build(
        VpnSettings(
          xrayMode: XrayMode.warp,
          xrayVariant: variant,
          warpRegistered: true,
          warpEndpoints: const ['162.159.192.4:2408'],
        ),
        warpAccount: account,
      );
    }
    for (final fragment in [true, false]) {
      for (final noise in [true, false]) {
        out['serverless-f$fragment-n$noise'] = XrayConfigBuilder.build(
          VpnSettings(
            xrayMode: XrayMode.serverless,
            serverlessFragment: fragment,
            serverlessNoise: noise,
          ),
        );
      }
    }
    chainLinks.forEach((name, link) {
      out['chain-$name'] = {
        'log': {'loglevel': 'warning'},
        'inbounds': [
          {
            'tag': 'socks-in',
            'protocol': 'socks',
            'listen': '127.0.0.1',
            'port': 10808,
            'settings': {'udp': true, 'auth': 'noauth'},
          },
        ],
        'outbounds': [
          chainProxyOutbound(link),
          {'protocol': 'freedom', 'tag': 'direct'},
        ],
        'routing': {
          'rules': [
            {'type': 'field', 'network': 'tcp,udp', 'outboundTag': 'exit'},
          ],
        },
      };
    });
    return out;
  }

  bool hasNull(Object? v) =>
      v == null ||
      (v is Map && v.values.any(hasNull)) ||
      (v is List && v.any(hasNull));

  test('config matrix: no nulls, all outbounds routed, dump for xray -test',
      () {
    final configs = matrix();
    expect(configs.length, greaterThan(15));
    final dir = Platform.environment['XRAY_MATRIX_DIR'];
    for (final entry in configs.entries) {
      expect(hasNull(entry.value), isFalse, reason: '${entry.key} has nulls');
      final rules =
          ((entry.value['routing'] as Map)['rules'] as List).cast<Map>();
      final routed = rules.map((r) => r['outboundTag']).toSet();
      for (final o in (entry.value['outbounds'] as List).cast<Map>()) {
        if (o['tag'] == 'block' || o['tag'] == 'direct') continue;
        expect(routed, contains(o['tag']),
            reason: '${entry.key}: ${o['tag']} unrouted');
      }
      if (dir != null && dir.isNotEmpty) {
        Directory(dir).createSync(recursive: true);
        File('$dir/${entry.key}.json')
            .writeAsStringSync(jsonEncode(entry.value));
      }
    }
  });
}
