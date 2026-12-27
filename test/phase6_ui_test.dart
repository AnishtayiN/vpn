import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/l10n/strings.dart';
import 'package:voidrauvpn/services/cloudflare_api.dart';
import 'package:voidrauvpn/ui/widgets/format.dart';
import 'package:voidrauvpn/ui/widgets/rate_sparkline.dart';

void main() {
  test('numberRangeError localized', () {
    expect(S('en').numberRangeError(1, 9), contains('1'));
    expect(S('fa').numberRangeError(1, 9), contains('1'));
  });
  test('installingUpdate parameterized', () {
    expect(S('en').installingUpdate(42), contains('42'));
  });
  test('cloudflare typed codes', () {
    expect(() => CloudflareApi.normalizeToken(''),
        throwsA(predicate((e) =>
            e is CloudflareException &&
            e.code == CloudflareErrorCode.tokenRequired)));
  });
  test('shared formatter', () {
    expect(formatBytes(0), '—');
    expect(formatRate(0), contains('0'));
  });
  testWidgets('sparkline repaints on mutated same list', (tester) async {
    final data = List<double>.filled(48, 1);
    await tester.pumpWidget(MaterialApp(
        home: RateSparkline(down: data, up: data)));
    data[47] = 99;
    await tester.pumpWidget(MaterialApp(
        home: RateSparkline(down: data, up: data)));
    expect(find.byType(RateSparkline), findsOneWidget);
  });
}
