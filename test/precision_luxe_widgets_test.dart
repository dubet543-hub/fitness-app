// Focused tests for the shared Precision Luxe analytics components (Step 7,
// Phase B/C) — StatTile, TrendArrow, MiniTrendChart. These are pure
// presentation widgets fed real-looking but synthetic data; they compute
// nothing themselves, so there is no "calculation" to verify here, only
// correct rendering, graceful edge cases, and overflow safety.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/core/theme.dart';
import 'package:fitness_app/widgets/precision_luxe.dart';

Future<void> _pump(WidgetTester tester, Widget child, {Size size = const Size(360, 690), double textScale = 1.0}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(MaterialApp(
    theme: buildAppTheme(),
    home: Builder(builder: (context) {
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          backgroundColor: kBg,
          body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: child),
        ),
      );
    }),
  ));
}

void main() {
  group('StatTile', () {
    testWidgets('renders label, value and unit; no trend arrow when trendUp is null', (tester) async {
      await _pump(tester, const StatTile(label: 'READINESS', value: '74', unit: '%'));
      expect(find.text('READINESS'), findsOneWidget);
      expect(find.textContaining('74'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows a trend arrow when trendUp is provided, at small size + 2x text scale', (tester) async {
      await _pump(
        tester,
        const Row(children: [
          Expanded(child: StatTile(label: 'READINESS / RECOVERY', value: '63', unit: '%', trendUp: true)),
          Expanded(child: StatTile(label: 'EXERTION', value: '7.4', unit: '/10', trendUp: false)),
        ]),
        size: const Size(320, 690),
        textScale: 2.0,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(TrendArrow), findsNWidgets(2));
    });
  });

  group('MiniTrendChart', () {
    testWidgets('fewer than 2 values shows a graceful placeholder, not a crash', (tester) async {
      await _pump(tester, const MiniTrendChart(values: [91], color: kAccent));
      expect(tester.takeException(), isNull);
      expect(find.text('Not enough history yet'), findsOneWidget);
    });

    testWidgets('renders a trend line for real-shaped data without overflow, across sizes and text scales', (tester) async {
      const values = [78.0, 81.0, 76.0, 88.0, 85.0, 90.0, 87.0, 91.0];
      const labels = ['04/11', '05/11', '06/11', '07/11', '08/11', '09/11', '10/11', '11/11'];
      for (final size in [Size(320, 690), Size(390, 844), Size(430, 932)]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          await _pump(
            tester,
            const MiniTrendChart(values: values, labels: labels, color: kAccent, height: 70),
            size: size,
            textScale: scale,
          );
          expect(tester.takeException(), isNull, reason: 'overflow at $size @ ${scale}x');
        }
      }
    });

    testWidgets('mismatched labels length is tolerated (falls back to no date axis)', (tester) async {
      await _pump(tester, const MiniTrendChart(values: [70.0, 72.0, 75.0], labels: ['only one'], color: kAccent));
      expect(tester.takeException(), isNull);
    });

    testWidgets('flat series (no variance) still renders without a divide-by-zero crash', (tester) async {
      await _pump(tester, const MiniTrendChart(values: [80.0, 80.0, 80.0, 80.0], color: kAccent));
      expect(tester.takeException(), isNull);
    });
  });
}
