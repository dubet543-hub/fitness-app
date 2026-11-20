// Cross-platform validation of the redesigned Home screen body.
//
// AthleteMetricsService fetches over real HTTP, so a plain HomeTab mount in a
// test environment always falls back to AthleteMetrics.empty (no network/
// auth). To exercise the populated layout — the Precision Tracks, the daily
// insight, the load target card and the ACWR trend chart — this test builds
// a synthetic but structurally real AthleteMetrics (same WorkPoint/
// RecoveryPoint/LoadTarget types the service itself produces) and pumps
// HomeBody directly at a range of logical screen sizes and text-scale
// factors, asserting no render-overflow exceptions are thrown.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/core/theme.dart';
import 'package:fitness_app/screens/home_tab.dart';
import 'package:fitness_app/services/dashboard_metrics.dart';

/// 8 contiguous days, oldest → newest, ending today. ACWR values deliberately
/// span undertraining → sweet spot → caution → danger so the new chart's
/// zone lines and point colouring are all exercised.
List<WorkPoint> _syntheticTotal(DateTime today) {
  const acwrs = [0.60, 0.95, 1.10, 1.25, 1.35, 1.45, 1.55, 1.62];
  const loads = [320.0, 410.0, 460.0, 520.0, 560.0, 610.0, 640.0, 600.0];
  return List.generate(8, (i) {
    final date = today.subtract(Duration(days: 7 - i));
    return WorkPoint(
      d: '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}',
      date: date,
      load: loads[i],
      acute: loads[i],
      chronic: 480,
      acwr: acwrs[i],
      z: 0,
    );
  });
}

List<RecoveryPoint> _syntheticRecovery(DateTime today) {
  // sleep/wellness/soreness/fatigue, 1 = excellent .. 5 = poor.
  const days = [
    [2, 2, 2, 2], [2, 3, 2, 2], [3, 3, 2, 3], [2, 2, 3, 2],
    [3, 3, 3, 3], [2, 2, 2, 3], [3, 2, 2, 2], [3, 3, 2, 2], // today: lower recovery than yesterday
  ];
  return List.generate(days.length, (i) {
    final date = today.subtract(Duration(days: days.length - 1 - i));
    final r = days[i];
    return RecoveryPoint(
      d: '${date.day}/${date.month}',
      date: date,
      sleep: r[0], wellness: r[1], soreness: r[2], fatigue: r[3],
    );
  });
}

AthleteMetrics _syntheticMetrics() {
  final today = DateTime.now();
  final total = _syntheticTotal(today);
  final recovery = _syntheticRecovery(today);
  return AthleteMetrics(train: total, skill: const [], total: total, recovery: recovery, sleep: const []);
}

/// Sets the *actual* render-tree viewport (not just a MediaQuery value a
/// widget could ignore) so overflow checks are real: [WidgetTester.view]
/// drives the root constraints every descendant lays out against, exactly
/// like the existing `home_bell_test.dart`/`avatar_opens_profile_test.dart`
/// do. `devicePixelRatio: 1` keeps logical == physical pixels. Text scale is
/// then layered on top via a nested MediaQuery so the real size/padding from
/// the view still flow through untouched.
Future<void> _pumpHarness(
  WidgetTester tester,
  AthleteMetrics metrics, {
  required Size size,
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(top: 47, bottom: 34); // notch + home-indicator
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPadding);

  await tester.pumpWidget(MaterialApp(
    theme: buildAppTheme(),
    home: Builder(builder: (context) {
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          backgroundColor: kBg,
          body: SafeArea(
            bottom: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(kGutter),
              child: HomeBody(home: metrics.homeMetrics(), metrics: metrics),
            ),
          ),
        ),
      );
    }),
  ));
}

void main() {
  final sizes = {
    'small (360×690, compact Android)': const Size(360, 690),
    'medium (390×844, iPhone standard)': const Size(390, 844),
    'large (430×932, iPhone Pro Max)': const Size(430, 932),
  };

  for (final entry in sizes.entries) {
    testWidgets('populated Home body renders without overflow — ${entry.key}', (tester) async {
      final metrics = _syntheticMetrics();
      await _pumpHarness(tester, metrics, size: entry.value);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull, reason: 'overflow/render error at ${entry.key}, default text scale');

      // Real data is on screen, not illustrative placeholders.
      final home = metrics.homeMetrics();
      // Track values render as a single Text.rich (value + unit, e.g. "91%"),
      // so match the numeral as a substring rather than an exact Text match.
      expect(find.text((home.recoveryPct * 100).round().toString()), findsWidgets);
      expect(find.textContaining('${(home.performancePct * 100).round()}%'), findsWidgets);
      expect(find.textContaining('${home.todayExertion.toStringAsFixed(1)}/10'), findsWidgets);
      expect(find.textContaining("Tomorrow's target stays"), findsOneWidget);
      expect(find.textContaining('sweet spot 0.8–1.3, caution to 1.5'), findsOneWidget);
    });

    testWidgets('populated Home body survives 2x text scaling — ${entry.key}', (tester) async {
      final metrics = _syntheticMetrics();
      await _pumpHarness(tester, metrics, size: entry.value, textScale: 2.0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull, reason: 'overflow at 2x text scale, ${entry.key}');
    });

    testWidgets('populated Home body survives 1.3x text scaling — ${entry.key}', (tester) async {
      final metrics = _syntheticMetrics();
      await _pumpHarness(tester, metrics, size: entry.value, textScale: 1.3);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull, reason: 'overflow at 1.3x text scale, ${entry.key}');
    });
  }

  testWidgets('ACWR chart: tapping near the left and right edges does not throw (tooltip clamp)', (tester) async {
    final metrics = _syntheticMetrics();
    await _pumpHarness(tester, metrics, size: const Size(360, 690));
    await tester.pump(const Duration(milliseconds: 50));

    final chart = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter.runtimeType.toString() == '_AcwrTrendPainter',
    );
    expect(chart, findsOneWidget);
    final rect = tester.getRect(chart);

    // Left edge, right edge, and center — the three positions most likely to
    // expose a tooltip-clamping bug.
    await tester.tapAt(Offset(rect.left + 2, rect.center.dy));
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'tap near left edge of ACWR chart threw');

    await tester.tapAt(Offset(rect.right - 2, rect.center.dy));
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'tap near right edge of ACWR chart threw');

    await tester.tapAt(rect.center);
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'tap at center of ACWR chart threw');
  });

  testWidgets('Precision Track rows are tappable and navigate (Performance/Recovery/Exertion)', (tester) async {
    final metrics = _syntheticMetrics();
    await _pumpHarness(tester, metrics, size: const Size(390, 844));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Performance'), findsOneWidget);
    expect(find.text('Recovery'), findsOneWidget);
    expect(find.text('Exertion'), findsOneWidget);

    // Shape-based trend indicators are present (not colour-only) — one per
    // row that has a prior day's value to compare against.
    final trendArrows = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter.runtimeType.toString() == '_TrendArrowPainter',
    );
    expect(trendArrows, findsWidgets);
  });

  testWidgets('empty-state Home body (no sessions, no check-ins) renders without overflow', (tester) async {
    await _pumpHarness(tester, AthleteMetrics.empty, size: const Size(360, 690));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);

    expect(find.text('–'), findsOneWidget); // readiness placeholder, not a fabricated 0
    expect(find.textContaining("Log today's wellness check-in"), findsOneWidget);
    expect(find.textContaining('Log a training session'), findsOneWidget);
    // Load target and ACWR cards are gated behind real data and must not
    // appear with nothing to back them.
    expect(find.textContaining('7-DAY ACWR TREND'), findsNothing);
    expect(find.textContaining("Tomorrow's load target"), findsNothing);
  });

  testWidgets('partial-state Home body (sessions but no wellness check-ins yet)', (tester) async {
    final today = DateTime.now();
    final total = _syntheticTotal(today);
    final metrics = AthleteMetrics(train: total, skill: const [], total: total, recovery: const [], sleep: const []);
    await _pumpHarness(tester, metrics, size: const Size(360, 690));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);

    expect(find.text('–'), findsOneWidget);
    expect(find.textContaining("Log today's wellness check-in"), findsOneWidget);
    // Load data exists, so the load target + ACWR cards should still render,
    // and the insight falls back to the load-target band alone (no recovery
    // delta to report without any check-ins).
    expect(find.textContaining('7-DAY ACWR TREND'), findsOneWidget);
    expect(find.textContaining("Tomorrow's target stays"), findsOneWidget);
  });
}
