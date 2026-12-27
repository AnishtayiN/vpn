import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart' hide EnginePhase;
import 'package:voidrauvpn/models/engine_state.dart';
import 'package:voidrauvpn/models/settings.dart';
import 'package:voidrauvpn/services/vpn_controller.dart';
import 'package:voidrauvpn/theme/voidrau_theme.dart';
import 'package:voidrauvpn/ui/pages/connect_page.dart';

/// Regression tests for the v1.10.1 frozen stats card: connected through a
/// Psiphon chain hop, the exit IP/duration/rate stayed skeleton placeholders
/// and the totals never moved while the HTTPS geo lookup through the hop
/// was still running (it gated the whole dashboard).
void main() {
  group('chainExitAcceptable', () {
    test('known exit is accepted regardless of traffic proof', () {
      expect(
        VpnController.chainExitAcceptable(
            exitKnown: true, trafficProven: false),
        isTrue,
      );
    });

    test('unknown exit is accepted only when hop traffic is proven', () {
      expect(
        VpnController.chainExitAcceptable(
            exitKnown: false, trafficProven: true),
        isTrue,
      );
      expect(
        VpnController.chainExitAcceptable(
            exitKnown: false, trafficProven: false),
        isFalse,
      );
    });
  });

  testWidgets(
      'hero card shows live rate, totals and duration while the exit IP '
      'is still being detected', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final c = VpnController();
    c.settings.language = LanguageChoice.en;
    final now = DateTime.now();
    c.snapshot = EngineSnapshot(
      phase: EnginePhase.connected,
      message: 'Protected',
      // Exit identity not detected yet — the skeleton case.
      ip: '',
      country: '',
      downloadBytes: 2048,
      uploadBytes: 1024,
      connectedAt: now.subtract(const Duration(seconds: 65)),
    );
    // Two counter samples 2 s apart: 4 KB/s down, 2 KB/s up.
    c.rate.update(0, 0, at: now.subtract(const Duration(seconds: 2)));
    c.rate.update(8192, 4096, at: now);

    await tester.pumpWidget(
      MaterialApp(
        theme: VoidrauTheme.dark(),
        locale: const Locale('en'),
        supportedLocales: const [Locale('fa'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(body: ConnectPage(controller: c)),
      ),
    );
    await tester.pump();

    // Rate · total lines are populated, not the detecting dash.
    expect(find.textContaining('4 KB/s'), findsWidgets);
    expect(find.textContaining('2 KB/s'), findsWidgets);
    // Duration ticks from connectedAt even with no exit IP.
    expect(find.textContaining('00:01:'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
