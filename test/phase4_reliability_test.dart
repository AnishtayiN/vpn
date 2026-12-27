import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' hide EnginePhase;
import 'package:voidrauvpn/models/engine_state.dart';
import 'package:voidrauvpn/services/async_lock.dart';
import 'package:voidrauvpn/services/platform_engine.dart';
import 'package:voidrauvpn/services/remote_config.dart';
import 'package:voidrauvpn/services/update_service.dart';
import 'package:voidrauvpn/services/vpn_controller.dart';
import 'package:voidrauvpn/services/windows_proxy.dart';
import 'package:voidrauvpn/services/xray_engine.dart';

/// Phase 4 (Dart controller/engine) regression tests. The controller
/// state machine itself needs a live engine, so — like the watchdog
/// and exit-filter tests — these pin the pure decisions the fixes
/// were factored into, plus the two behaviours observable on the
/// test host (lock serialization, Windows status events, proxy
/// snapshot retention).
void main() {
  group('AsyncLock (unserialized disconnect/stop)', () {
    test('operations run one at a time, in call order', () async {
      final lock = AsyncLock();
      final order = <String>[];
      Future<void> op(String name, int ms) => lock.run(() async {
            order.add('$name:start');
            await Future<void>.delayed(Duration(milliseconds: ms));
            order.add('$name:end');
          });
      // The slow first op must finish before the fast second starts:
      // without the lock the order would interleave.
      await Future.wait([op('stop', 30), op('start', 1), op('stop2', 1)]);
      expect(order, [
        'stop:start',
        'stop:end',
        'start:start',
        'start:end',
        'stop2:start',
        'stop2:end',
      ]);
    });

    test('a failed operation does not poison the queue', () async {
      final lock = AsyncLock();
      await expectLater(
        lock.run(() async => throw StateError('boom')),
        throwsStateError,
      );
      expect(await lock.run(() async => 42), 42);
    });

    test('results and errors reach their own caller', () async {
      final lock = AsyncLock();
      final a = lock.run(() async => 'a');
      final b = lock.run(() async => throw StateError('b failed'));
      final c = lock.run(() async => 'c');
      expect(await a, 'a');
      await expectLater(b, throwsStateError);
      expect(await c, 'c');
    });
  });

  group('exitSearchNeedsRestart (keepSearchingForExit dead branch)', () {
    test('max-tries exhaustion restarts: not busy, wantUp, error', () {
      expect(
        VpnController.exitSearchNeedsRestart(
          busy: false,
          wantUp: true,
          phase: EnginePhase.error,
        ),
        isTrue,
      );
    });

    test('a running search is not restarted', () {
      expect(
        VpnController.exitSearchNeedsRestart(
          busy: true,
          wantUp: true,
          phase: EnginePhase.scanning,
        ),
        isFalse,
      );
      expect(
        VpnController.exitSearchNeedsRestart(
          busy: true,
          wantUp: true,
          phase: EnginePhase.error,
        ),
        isFalse,
      );
    });

    test('nothing wanted, nothing running: restart', () {
      expect(
        VpnController.exitSearchNeedsRestart(
          busy: false,
          wantUp: false,
          phase: EnginePhase.disconnected,
        ),
        isTrue,
      );
    });

    test('connected tunnel is left alone', () {
      expect(
        VpnController.exitSearchNeedsRestart(
          busy: false,
          wantUp: true,
          phase: EnginePhase.connected,
        ),
        isFalse,
      );
    });
  });

  group('tryParseSettings (corrupt settings brick boot)', () {
    test('null and empty mean no stored settings', () {
      expect(VpnController.tryParseSettings(null), isNull);
      expect(VpnController.tryParseSettings(''), isNull);
    });

    test('corrupt JSON reads as null, never throws', () {
      expect(VpnController.tryParseSettings('not json {{{'), isNull);
      expect(VpnController.tryParseSettings('{"socksPort":'), isNull);
    });

    test('valid JSON of the wrong shape reads as null', () {
      expect(VpnController.tryParseSettings('[1,2,3]'), isNull);
      expect(VpnController.tryParseSettings('"settings"'), isNull);
      expect(VpnController.tryParseSettings('42'), isNull);
    });

    test('a stored blob round-trips', () {
      final parsed = VpnController.tryParseSettings(
          jsonEncode({'socksPort': 1900, 'exitMaxTries': 3}));
      expect(parsed, isNotNull);
      expect(parsed!.socksPort, 1900);
      expect(parsed.exitMaxTries, 3);
    });
  });

  group('force-update prereleases', () {
    test('prerelease suffixes are recognised', () {
      expect(UpdateService.isPrereleaseVersion('2.0.0-rc1'), isTrue);
      expect(UpdateService.isPrereleaseVersion('v1.9.0-beta.2'), isTrue);
      expect(UpdateService.isPrereleaseVersion('1.9.0'), isFalse);
      expect(UpdateService.isPrereleaseVersion('1.9.0+build5'), isFalse);
    });

    test('a prerelease never counts as newer, even with a higher core',
        () {
      expect(UpdateService.isNewer('2.0.0-rc1', '1.9.0'), isFalse);
      expect(UpdateService.isNewer('1.9.1-rc1', '1.9.0'), isFalse);
    });

    test('a full release supersedes a running prerelease', () {
      expect(UpdateService.isNewer('1.9.0', '1.9.0-rc1'), isTrue);
      expect(UpdateService.isNewer('1.9.1', '1.9.0-rc1'), isTrue);
    });

    test('ordinary comparisons are unchanged', () {
      expect(UpdateService.isNewer('1.9.1', '1.9.0'), isTrue);
      expect(UpdateService.isNewer('1.9.0', '1.9.0'), isFalse);
      expect(UpdateService.isNewer('1.8.9', '1.9.0'), isFalse);
      expect(UpdateService.isNewer('2.0.0', '1.9.9'), isTrue);
    });

    test('the remote-config pause flag parses through flags', () {
      final cfg = RemoteConfig.fromJson({
        'flags': {'forceUpdatePaused': true},
      });
      expect(cfg.flag('forceUpdatePaused'), isTrue);
      expect(RemoteConfig.empty.flag('forceUpdatePaused'), isFalse);
    });
  });

  group('XrayEngine.waitDecision (120 s wait on a dead core)', () {
    test('running succeeds', () {
      expect(XrayEngine.waitDecision({'running': true}),
          XrayWaitDecision.running);
    });

    test('an exited Windows core fails fast', () {
      expect(
        XrayEngine.waitDecision({'running': false, 'exited': true}),
        XrayWaitDecision.failed,
      );
    });

    test('not-running alone keeps waiting (Android service starting)',
        () {
      expect(XrayEngine.waitDecision({'running': false}),
          XrayWaitDecision.waiting);
      expect(XrayEngine.waitDecision({}), XrayWaitDecision.waiting);
    });

    test('a new native error fails fast, a stale one does not', () {
      expect(
        XrayEngine.waitDecision(
          {'running': false, 'error': 'xray_start: bad config'},
          initialError: '',
        ),
        XrayWaitDecision.failed,
      );
      expect(
        XrayEngine.waitDecision(
          {'running': false, 'error': 'xray_start: old failure'},
          initialError: 'xray_start: old failure',
        ),
        XrayWaitDecision.waiting,
      );
    });
  });

  group('WindowsEngine.exitShouldFailSession (stale core exit)', () {
    test('the current core dying under a live session fails it', () {
      for (final phase in [
        EnginePhase.connected,
        EnginePhase.connecting,
        EnginePhase.scanning,
      ]) {
        expect(
          WindowsEngine.exitShouldFailSession(
            isCurrentProcess: true,
            stopping: false,
            phase: phase,
          ),
          isTrue,
          reason: '$phase',
        );
      }
    });

    test('a stale process never fails the fresh session', () {
      expect(
        WindowsEngine.exitShouldFailSession(
          isCurrentProcess: false,
          stopping: false,
          phase: EnginePhase.connected,
        ),
        isFalse,
      );
    });

    test('our own teardown is not a drop', () {
      expect(
        WindowsEngine.exitShouldFailSession(
          isCurrentProcess: true,
          stopping: true,
          phase: EnginePhase.connected,
        ),
        isFalse,
      );
    });

    test('no live session, nothing to fail', () {
      expect(
        WindowsEngine.exitShouldFailSession(
          isCurrentProcess: true,
          stopping: false,
          phase: EnginePhase.disconnected,
        ),
        isFalse,
      );
      expect(
        WindowsEngine.exitShouldFailSession(
          isCurrentProcess: true,
          stopping: false,
          phase: EnginePhase.error,
        ),
        isFalse,
      );
    });
  });

  group('WindowsEngine status events (_emit was empty)', () {
    test('stop() publishes disconnecting then disconnected', () async {
      final engine = WindowsEngine.instance;
      final events = <Map<String, dynamic>>[];
      final sub = engine.statusEvents.listen(events.add);
      try {
        engine.phase = EnginePhase.connected;
        engine.message = 'test session';
        await engine.stop();
        // Broadcast delivery is async; let it flush.
        await Future<void>.delayed(Duration.zero);
        final phases = events.map((e) => e['phase']).toList();
        expect(events.every((e) => e['type'] == 'status'), isTrue);
        expect(phases, contains(EnginePhase.disconnecting.name));
        expect(phases.last, EnginePhase.disconnected.name);
      } finally {
        await sub.cancel();
        engine.phase = EnginePhase.disconnected;
        engine.message = '';
      }
    });
  });

  group('proxy snapshot retention (failed restore)', () {
    late Directory dir;
    late String? savedStateDir;
    final proxy = WindowsSystemProxy.instance;

    setUp(() async {
      savedStateDir = proxy.stateDir;
      dir = await Directory.systemTemp.createTemp('phase4-proxy-test');
      proxy.stateDir = dir.path;
      await proxy.restore();
    });

    tearDown(() async {
      await proxy.restore();
      proxy.stateDir = savedStateDir;
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    File snapshotFile() =>
        File('${dir.path}${Platform.pathSeparator}proxy.snapshot');

    test('rememberOriginal adopts a leftover disk snapshot', () async {
      // A previous session's snapshot: the user's own proxy. The
      // current registry on this host reads as "direct", so if
      // rememberOriginal re-read it, the snapshot would be
      // overwritten with direct and the user's settings lost.
      await snapshotFile().writeAsString(jsonEncode(const ProxyState(
        enabled: true,
        server: 'http=proxy.example.com:8080',
        overrideList: '<local>',
      ).toJson()));
      await proxy.rememberOriginal();
      final saved = ProxyState.fromJson(
          jsonDecode(await snapshotFile().readAsString())
              as Map<String, dynamic>);
      expect(saved.enabled, isTrue);
      expect(saved.server, 'http=proxy.example.com:8080');
    });
  });
}
