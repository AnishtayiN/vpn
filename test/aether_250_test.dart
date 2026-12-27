import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/l10n/strings.dart';
import 'package:voidrauvpn/models/settings.dart';
import 'package:voidrauvpn/services/core_args.dart';
import 'package:voidrauvpn/services/core_errors.dart';
import 'package:voidrauvpn/services/core_update.dart';
import 'package:voidrauvpn/services/ios_policy.dart';

Map<String, String> env(VpnSettings s, {Protocol? override, bool windows = false}) =>
    CoreLaunch.environment(
      s,
      override: override,
      configPath: '/tmp/aether.toml',
      windowsMode: windows,
    );

void main() {
  group('core version gate (11.2)', () {
    test('minimum-version compare accepts 2.3/2.5/future, tag form too', () {
      expect(CoreLaunch.coreAtLeast('2.3.0', 2, 3), isTrue);
      expect(CoreLaunch.coreAtLeast('v2.3.0', 2, 3), isTrue);
      expect(CoreLaunch.coreAtLeast('v2.5.0', 2, 3), isTrue);
      expect(CoreLaunch.coreAtLeast('2.6.1', 2, 3), isTrue);
      expect(CoreLaunch.coreAtLeast('3.0.0', 2, 3), isTrue);
      expect(CoreLaunch.coreAtLeast('2.2.9', 2, 3), isFalse);
      expect(CoreLaunch.coreAtLeast('junk', 2, 3), isFalse);
      expect(CoreLaunch.coreAtLeast('', 2, 3), isFalse);
    });

    test('default core is 2.5.0 and helpers gate is open', () {
      expect(CoreLaunch.coreVersion, '2.5.0');
      expect(CoreLaunch.standaloneHopVerified, isTrue);
    });
  });

  group('breaking changes (11.3)', () {
    test('AETHER_PROTOCOL is never warp (2.5.0: warp = WireGuard)', () {
      for (final p in Protocol.values) {
        for (final hop in SecondHop.values) {
          for (final mode in StandaloneMode.values) {
            final e = env(VpnSettings(
                protocol: p, secondHop: hop, standaloneMode: mode));
            expect(e['AETHER_PROTOCOL'], isNot('warp'),
                reason: '$p/$hop/$mode');
            expect(e.containsKey('AETHER_INSECURE'), isFalse);
          }
        }
      }
    });

    test('bind validation: shape, port range, ipv4 octets', () {
      expect(CoreLaunch.validBind('127.0.0.1:1819'), '127.0.0.1:1819');
      expect(CoreLaunch.validBind('0.0.0.0:1819'), '0.0.0.0:1819');
      expect(CoreLaunch.validBind('[::1]:1819'), '[::1]:1819');
      expect(CoreLaunch.validBind('localhost:1080'), 'localhost:1080');
      expect(CoreLaunch.validBind('junk'), isNull);
      expect(CoreLaunch.validBind('999.1.1.1:1819'), isNull);
      expect(CoreLaunch.validBind('127.0.0.1:99999'), isNull);
      expect(CoreLaunch.validBind('127.0.0.1:0'), isNull);
      expect(CoreLaunch.validBind('127.0.0.1'), isNull);
      expect(CoreLaunch.validBind('127.0.0.1:abc'), isNull);
    });

    test('invalid persisted port falls back to the default bind', () {
      final s = VpnSettings(socksPort: 99999);
      expect(env(s)['AETHER_SOCKS'], '127.0.0.1:1819');
      expect(CoreLaunch.invalidBinds(s), isNotEmpty);
      expect(CoreLaunch.invalidBinds(VpnSettings()), isEmpty);
    });

    test('LAN-share bind is preserved on Windows', () {
      final s = VpnSettings(lanShare: true, socksPort: 1819);
      expect(env(s, windows: true)['AETHER_SOCKS'], '0.0.0.0:1819');
    });

    test('second-hop binds are well-formed', () {
      for (final hop in SecondHop.values) {
        if (hop == SecondHop.off) continue;
        final e = env(VpnSettings(secondHop: hop));
        final bind = e['AETHER_PSIPHON_BIND'] ?? e['AETHER_TOR_BIND'];
        expect(bind, isNotNull, reason: '$hop');
        expect(CoreLaunch.validBind(bind!), bind);
      }
    });

    test('core bind/cert/upstream errors map to localized messages', () {
      final fa = S('fa');
      final en = S('en');
      const bind =
          'Error: --bind junk is not an address and port aether can listen on, such as 127.0.0.1:1819';
      expect(friendlyCoreError(bind, en), contains('127.0.0.1:1819'));
      expect(friendlyCoreError(bind, fa), isNot(bind));
      expect(
          friendlyCoreError(
              'another program already listens there, so stop it', en),
          contains('already listening'));
      expect(friendlyCoreError('invalid peer certificate: UnknownIssuer', en),
          contains('captive portal'));
      expect(
          friendlyCoreError(
              '[-] tor cannot dial through the upstream proxy at 127.0.0.1:1080',
              en),
          contains('did not fall back to direct'));
    });
  });

  group('new features (11.4)', () {
    test('defaults preserve behaviour: no new env keys', () {
      final e = env(VpnSettings(protocol: Protocol.smart));
      for (final k in [
        'AETHER_HANDSHAKE_VIA',
        'AETHER_NAT64',
        'AETHER_OPENER',
        'AETHER_MASQUE_SNI',
        'AETHER_UPSTREAM',
      ]) {
        expect(e.containsKey(k), isFalse, reason: k);
      }
    });

    test('handshake-via: h3 masque only, not wg/h2/ipv6/reverse', () {
      final base = VpnSettings(
          protocol: Protocol.masque, handshakeVia: 'DE');
      expect(env(base)['AETHER_HANDSHAKE_VIA'], 'DE');
      expect(
          env(VpnSettings(protocol: Protocol.wg, handshakeVia: 'DE'))
              .containsKey('AETHER_HANDSHAKE_VIA'),
          isFalse);
      final h2 = VpnSettings(
          protocol: Protocol.masque,
          handshakeVia: 'DE',
          transport: MasqueTransport.h2);
      expect(env(h2).containsKey('AETHER_HANDSHAKE_VIA'), isFalse);
      final v6 = VpnSettings(
          protocol: Protocol.masque,
          handshakeVia: 'DE',
          ipVersion: IpVersion.v6);
      expect(env(v6).containsKey('AETHER_HANDSHAKE_VIA'), isFalse);
      final reverse = VpnSettings(
          protocol: Protocol.masque,
          handshakeVia: 'DE',
          secondHop: SecondHop.psiphonReverse);
      expect(env(reverse).containsKey('AETHER_HANDSHAKE_VIA'), isFalse);
      // junk region collapses to off
      expect(VpnSettings(handshakeVia: 'Germany').handshakeVia, '');
    });

    test('smart ladder: handshake-via only on the last rung, over h3', () {
      final base =
          VpnSettings(protocol: Protocol.smart, handshakeVia: 'DE');
      final ladder = CoreLaunch.smartLadder(base);
      for (var i = 0; i < ladder.length; i++) {
        final v = CoreLaunch.smartVariant(base,
            index: i, ladder: ladder, proto: ladder[i]);
        if (i == ladder.length - 1) {
          expect(v.handshakeVia, 'DE');
          expect(v.transport, MasqueTransport.h3);
        } else {
          expect(v.handshakeVia, '', reason: 'rung $i');
        }
      }
      // second pass last rung keeps h3 despite the carrier flip
      final v = CoreLaunch.smartVariant(base,
          index: ladder.length * 2 - 1,
          ladder: ladder,
          proto: ladder.last);
      expect(v.transport, MasqueTransport.h3);
      expect(env(v, override: Protocol.mim)['AETHER_HANDSHAKE_VIA'], 'DE');
    });

    test('gool NAT64: explicit pick only, exit rule wins', () {
      expect(
          env(VpnSettings(protocol: Protocol.gool, goolNat64: 'auto'))
              .containsKey('AETHER_NAT64'),
          isFalse);
      expect(env(VpnSettings(protocol: Protocol.gool, goolNat64: 'GB'))[
          'AETHER_NAT64'], 'GB');
      expect(env(VpnSettings(protocol: Protocol.gool, goolNat64: 'off'))[
          'AETHER_NAT64'], 'off');
      // not sent for non-gool protocols
      expect(
          env(VpnSettings(protocol: Protocol.masque, goolNat64: 'GB'))
              .containsKey('AETHER_NAT64'),
          isFalse);
      // exit allow-list DE refuses a GB NAT64 exit
      final ruled = VpnSettings(
        protocol: Protocol.gool,
        goolNat64: 'GB',
        exitFilter: ExitFilter.preferred,
        exitPreferred: const ['DE'],
      );
      expect(env(ruled).containsKey('AETHER_NAT64'), isFalse);
      final ok = VpnSettings(
        protocol: Protocol.gool,
        goolNat64: 'GB',
        exitFilter: ExitFilter.preferred,
        exitPreferred: const ['GB', 'DE'],
      );
      expect(env(ok)['AETHER_NAT64'], 'GB');
      expect(VpnSettings.normalizeNat64('XX'), 'auto');
    });

    test('opener governs the opening packet; QUIC_V2 not sent with it', () {
      final e = env(VpnSettings(
          protocol: Protocol.masque, opener: 'stun', quicV2: false));
      expect(e['AETHER_OPENER'], 'stun');
      expect(e.containsKey('AETHER_QUIC_V2'), isFalse);
      final auto = env(VpnSettings(
          protocol: Protocol.masque, opener: 'auto', quicV2: false));
      expect(auto.containsKey('AETHER_OPENER'), isFalse);
      expect(auto['AETHER_QUIC_V2'], '0');
      expect(VpnSettings.normalizeOpener('junk'), 'auto');
    });

    test('multi-SNI: validated comma list, junk dropped', () {
      final e = env(VpnSettings(
        protocol: Protocol.masque,
        masqueSni: const ['www.cloudflare.com', 'EXAMPLE.com', 'bad name', 'a,b'],
      ));
      expect(e['AETHER_MASQUE_SNI'], 'www.cloudflare.com,example.com');
      expect(
          env(VpnSettings(protocol: Protocol.wg, masqueSni: const ['a.com']))
              .containsKey('AETHER_MASQUE_SNI'),
          isFalse);
    });

    test('tor upstream: tor-only/reverse only, password never in JSON', () {
      const url = 'socks5://user:secret@127.0.0.1:1080';
      final only = VpnSettings(
          standaloneMode: StandaloneMode.torOnly, torUpstreamProxy: url);
      expect(env(only)['AETHER_UPSTREAM'], url);
      final reverse = VpnSettings(
          secondHop: SecondHop.torReverse, torUpstreamProxy: url);
      expect(env(reverse)['AETHER_UPSTREAM'], url);
      // chain tor is carried by the tunnel: upstream would reroute the
      // tunnel itself, so it is not sent
      final chain =
          VpnSettings(secondHop: SecondHop.tor, torUpstreamProxy: url);
      expect(env(chain).containsKey('AETHER_UPSTREAM'), isFalse);
      final json = jsonEncode(only.toJson());
      expect(json.contains('secret'), isFalse);
      expect(json.contains('socks5://127.0.0.1:1080'), isTrue);
      expect(VpnSettings.validTorUpstream(url), isTrue);
      expect(VpnSettings.validTorUpstream('http://127.0.0.1:8080'), isFalse);
      expect(VpnSettings.validTorUpstream('socks5://127.0.0.1'), isFalse);
      expect(VpnSettings.redactedTorUpstream(url), 'socks5://127.0.0.1:1080');
    });

    test('persistence roundtrip + migration-safe defaults', () {
      final s = VpnSettings(
        handshakeVia: 'NL',
        goolNat64: 'FI',
        opener: 'quic-v2',
        masqueSni: const ['www.cloudflare.com'],
        torUpstreamProxy: 'socks5://127.0.0.1:1080',
      );
      final back = VpnSettings.fromJson(
          jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
      expect(back.handshakeVia, 'NL');
      expect(back.goolNat64, 'FI');
      expect(back.opener, 'quic-v2');
      expect(back.masqueSni, ['www.cloudflare.com']);
      expect(back.torUpstreamProxy, 'socks5://127.0.0.1:1080');
      // old blob without the new keys: defaults, nothing enabled
      final old = VpnSettings.fromJson(<String, dynamic>{});
      expect(old.handshakeVia, '');
      expect(old.goolNat64, 'auto');
      expect(old.opener, 'auto');
      expect(old.masqueSni, isEmpty);
      expect(old.torUpstreamProxy, '');
      // copyWithProtocol carries them (ladder variants)
      final copy = s.copyWithProtocol(Protocol.gool);
      expect(copy.handshakeVia, 'NL');
      expect(copy.goolNat64, 'FI');
      expect(copy.masqueSni, ['www.cloudflare.com']);
    });

    test('iOS policy clears psiphon/tor-dependent 2.5.0 settings', () {
      final s = VpnSettings(
          handshakeVia: 'DE',
          torUpstreamProxy: 'socks5://127.0.0.1:1080');
      IosPolicy.normalize(s);
      expect(s.handshakeVia, '');
      expect(s.torUpstreamProxy, '');
    });
  });

  group('windows core update (11.6)', () {
    test('corePaths covers aether.exe AND the pt/ helpers', () {
      // A core-only update replacing the exe but leaving 2.4.0 helpers
      // would break Psiphon/Tor on 2.5.0 (no CWD helper loading).
      expect(CoreFileSet.isCorePath('aether.exe'), isTrue);
      expect(CoreFileSet.isCorePath('pt/psiphon-tunnel-core.exe'), isTrue);
      expect(CoreFileSet.isCorePath('pt/lyrebird.exe'), isTrue);
      expect(CoreFileSet.isCorePath(r'PT\Lyrebird.EXE'), isTrue);
    });

    test('zip-slip guard still rejects absolute and traversal paths', () {
      expect(CoreFileSet.isSafeArchivePath('/etc/passwd'), isFalse);
      expect(CoreFileSet.isSafeArchivePath(r'C:\evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath('../evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath('pt/../../evil.exe'), isFalse);
      expect(CoreFileSet.isSafeArchivePath('pt/lyrebird.exe'), isTrue);
    });
  });
}
