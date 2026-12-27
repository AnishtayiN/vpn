import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
// flutter_test re-exports its own EnginePhase (test binding lifecycle),
// which would collide with the app's tunnel phase of the same name.
import 'package:flutter_test/flutter_test.dart' hide EnginePhase;
import 'package:voidrauvpn/models/engine_state.dart';
import 'package:voidrauvpn/models/settings.dart';
import 'package:voidrauvpn/services/vpn_controller.dart';
import 'package:voidrauvpn/theme/voidrau_theme.dart';
import 'package:voidrauvpn/ui/pages/connect_page.dart';
import 'package:voidrauvpn/ui/pages/force_update_page.dart';
import 'package:voidrauvpn/ui/pages/speed_page.dart';
import 'package:voidrauvpn/ui/widgets/orb_button.dart';
import 'package:voidrauvpn/ui/widgets/rate_sparkline.dart';

/// Phase 8 widget tests. Everything here pumps a page/widget directly
/// with a bare [VpnController] (its constructor starts nothing; boot()
/// is what touches platform channels, and no test calls it), so no
/// full app bootstrap is needed. Pages that cannot render without
/// boot/platform state are deliberately not covered here.
Future<void> pumpPage(
  WidgetTester tester,
  Widget page, {
  Locale locale = const Locale('en'),
  double textScale = 1,
  Size size = const Size(800, 1200),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: VoidrauTheme.dark(),
      locale: locale,
      supportedLocales: const [Locale('fa'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(body: page),
    ),
  );
  await tester.pump();
}

VpnController englishController() {
  final c = VpnController();
  c.settings.language = LanguageChoice.en;
  return c;
}

void main() {
  group('OrbButton', () {
    testWidgets('tap activates and semantics carry label + hint',
        (tester) async {
      final semantics = tester.ensureSemantics();
      addTearDown(semantics.dispose);
      var taps = 0;
      await pumpPage(
        tester,
        Center(
          child: OrbButton(
            phase: EnginePhase.disconnected,
            label: 'CONNECT',
            hint: 'Tap to secure',
            size: 200,
            onTap: () => taps++,
          ),
        ),
      );
      expect(find.text('CONNECT'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('CONNECT')), findsWidgets);
      expect(find.bySemanticsLabel(RegExp('Tap to secure')), findsWidgets);

      await tester.tap(find.byType(OrbButton));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('Enter and Space activate while keyboard-focused',
        (tester) async {
      var taps = 0;
      final node = FocusNode();
      addTearDown(node.dispose);
      await pumpPage(
        tester,
        Center(
          child: OrbButton(
            phase: EnginePhase.disconnected,
            label: 'CONNECT',
            hint: 'Tap to secure',
            size: 200,
            focusNode: node,
            onTap: () => taps++,
          ),
        ),
      );
      // Unfocused keys do nothing.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(taps, 0);

      node.requestFocus();
      await tester.pump();
      expect(node.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(taps, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(taps, 2);

      // Other keys are ignored, not swallowed into a toggle.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      expect(taps, 2);
    });
  });

  group('RateSparkline', () {
    CustomPainter painterOf(WidgetTester tester) => tester
        .widget<CustomPaint>(
          find.descendant(
            of: find.byType(RateSparkline),
            matching: find.byType(CustomPaint),
          ),
        )
        .painter!;

    testWidgets('repaints only when the values actually change',
        (tester) async {
      await pumpPage(
        tester,
        const RateSparkline(down: [0, 10, 5], up: [0, 2, 8]),
      );
      final first = painterOf(tester);

      // Same values in fresh lists: no repaint needed.
      await pumpPage(
        tester,
        const RateSparkline(down: [0, 10, 5], up: [0, 2, 8]),
      );
      expect(painterOf(tester).shouldRepaint(first), isFalse);

      // A shifted history (same length, same last value) still repaints:
      // at the history cap every point moves left.
      await pumpPage(
        tester,
        const RateSparkline(down: [10, 5, 5], up: [0, 2, 8]),
      );
      expect(painterOf(tester).shouldRepaint(first), isTrue);
    });

    testWidgets('empty, single-point and all-zero histories render',
        (tester) async {
      for (final data in <List<double>>[
        const [],
        const [7],
        const [0, 0, 0],
      ]) {
        await pumpPage(tester, RateSparkline(down: data, up: data));
        expect(find.byType(RateSparkline), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('ForceUpdatePage', () {
    testWidgets('renders versions, install action and notes',
        (tester) async {
      final c = englishController();
      c.update = const UpdateInfo(
        current: '1.3.1',
        latest: '9.9.9',
        notes: 'Shiny new core.',
        available: true,
      );
      await pumpPage(tester, ForceUpdatePage(controller: c),
          size: const Size(800, 1800));
      expect(find.text('A new version is out'), findsOneWidget);
      expect(find.text('This version has been disabled'), findsOneWidget);
      expect(find.text('Download & install now'), findsOneWidget);
      expect(find.textContaining('v9.9.9'), findsWidgets);
      expect(find.textContaining('v1.3.1'), findsWidgets);
      expect(find.text('Shiny new core.'), findsOneWidget);
    });

    testWidgets('downloading state shows progress instead of install',
        (tester) async {
      final c = englishController();
      c.update = const UpdateInfo(
        current: '1.3.1',
        latest: '9.9.9',
        available: true,
      );
      c.downloading = true;
      c.downloadProgress = 0.42;
      await pumpPage(tester, ForceUpdatePage(controller: c),
          size: const Size(800, 1800));
      expect(find.text('Downloading… 42%'), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      expect(find.text('Download & install now'), findsNothing);
    });
  });

  group('ConnectPage phase labels', () {
    // phase -> (orb label, status title), English strings.
    const cases = <EnginePhase, (String, String)>{
      EnginePhase.disconnected: ('CONNECT', 'Ready'),
      EnginePhase.connecting: ('CONNECTING…', 'Connecting…'),
      EnginePhase.scanning: ('CONNECTING…', 'Scanning…'),
      EnginePhase.preparing: ('CONNECTING…', 'Connecting…'),
      EnginePhase.reconnecting: ('CONNECTING…', 'Reconnecting…'),
      EnginePhase.connected: ('DISCONNECT', 'Protected'),
      EnginePhase.disconnecting: ('DISCONNECTING…', 'Disconnecting…'),
      EnginePhase.error: ('CONNECT', 'Connection error'),
    };
    for (final entry in cases.entries) {
      testWidgets('${entry.key.name} shows its orb + status labels',
          (tester) async {
        final c = englishController();
        c.snapshot = EngineSnapshot(phase: entry.key);
        await pumpPage(tester, ConnectPage(controller: c));
        expect(find.byType(OrbButton), findsOneWidget);
        expect(find.text(entry.value.$1), findsOneWidget);
        // Title appears in the status pill and the heading (and, except
        // when disconnected, again as the orb hint).
        expect(find.text(entry.value.$2), findsWidgets);
      });
    }
  });

  testWidgets('SpeedPage renders its live-traffic card + sparkline',
      (tester) async {
    final c = englishController();
    await pumpPage(tester, SpeedPage(controller: c),
        size: const Size(800, 1600));
    expect(find.text('Speed & performance'), findsOneWidget);
    expect(find.text('Live traffic'), findsOneWidget);
    expect(find.byType(RateSparkline), findsOneWidget);
  });

  group('fa locale + large text', () {
    for (final scale in [1.5, 2.0]) {
      testWidgets('ConnectPage does not overflow at text scale $scale',
          (tester) async {
        // Default settings language is fa; the page must survive a
        // phone-width surface with doubled Persian text.
        final c = VpnController();
        await pumpPage(
          tester,
          ConnectPage(controller: c),
          locale: const Locale('fa'),
          textScale: scale,
          size: const Size(390, 844),
        );
        expect(find.text('اتصال'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
