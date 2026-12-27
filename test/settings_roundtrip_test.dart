import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/models/settings.dart';

/// Settings JSON round trips (split out of the old widget_test.dart,
/// which contained no widget tests — Phase 8).
void main() {
  test('settings roundtrip', () {
    final s = VpnSettings(protocol: Protocol.mim, lanShare: true);
    final copy = VpnSettings.fromJson(s.toJson());
    expect(copy.protocol, Protocol.mim);
    expect(copy.socksBind, '127.0.0.1:1819');
  });
  test('the tunnel MTU and the core MTU are separate settings', () {
    // The device side is terminated inside the bridge, so it can be large
    // without touching what the core puts on the wire.
    final device = VpnSettings(tunMtu: 8500, coreMtu: 0);
    expect(device.deviceMtu, 8500);
    expect(device.coreMtuOverride, 0);
    final core = VpnSettings(coreMtu: 1200);
    expect(core.coreMtuOverride, 1200);
    expect(VpnSettings(coreMtu: 100).coreMtuOverride, 576);
  });
  test('a paused exit rule survives the settings round trip', () {
    final s = VpnSettings(
      exitRulePaused: true,
      exitPreferred: const ['DE'],
      exitBlocked: const ['IR', 'RU'],
    );
    final back = VpnSettings.fromJson(s.toJson());
    expect(back.exitRulePaused, isTrue);
    expect(back.exitPreferred, ['DE']);
    expect(back.exitBlocked, ['IR', 'RU']);
    // Not paused is the default, so an older saved blob keeps the old meaning.
    expect(VpnSettings.fromJson(VpnSettings().toJson()).exitRulePaused, isFalse);
  });
  test('advanced settings roundtrip', () {
    final s = VpnSettings(
      bypassLan: false,
      ipv6Tunnel: true,
      watchdog: false,
      autoDownload: true,
      orbStyle: OrbStyle.classic,
      socksPort: 2020,
      keepalive: 9,
      tunMtu: 1280,
      stallTimeout: 45,
      logLevel: 'debug',
    );
    final copy = VpnSettings.fromJson(s.toJson());
    expect(copy.bypassLan, false);
    expect(copy.ipv6Tunnel, true);
    expect(copy.watchdog, false);
    expect(copy.autoDownload, true);
    expect(copy.orbStyle, OrbStyle.classic);
    expect(copy.socksPort, 2020);
    expect(copy.keepalive, 9);
    expect(copy.tunMtu, 1280);
    expect(copy.stallTimeout, 45);
    expect(copy.logLevel, 'debug');
  });
}
