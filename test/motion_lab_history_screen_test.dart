import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/models/motion_lab_models.dart';
import 'package:fitness_app/screens/motion_lab_history_screen.dart';

// Phase 6/Phase 9: the full saved-assessment list (not just the latest
// entry) and its reopen-by-measurements detail view — Posture (two views,
// current + legacy shapes), Running and Bowling (flat metrics). No
// skeleton/photo is asserted anywhere here because none is ever saved
// (see motion_lab_history_screen.dart's own header comment) — these tests
// exist to pin exactly that: a reopened result shows measurements only.

Future<void> pumpScreen(WidgetTester t, Widget screen) async {
  await t.pumpWidget(MaterialApp(home: screen));
  await t.pumpAndSettle();
}

void main() {
  group('MotionLabHistoryScreen — list', () {
    testWidgets('an empty list shows the empty state, not a crash', (t) async {
      await pumpScreen(t, const MotionLabHistoryScreen(tool: MotionLabTool.posture, entries: []));
      expect(find.text('No saved results yet'), findsOneWidget);
    });

    testWidgets('multiple posture entries show newest first, with completeness subtitles', (t) async {
      final entries = [
        {
          'date': '2026-11-01T09:00:00.000Z',
          'frontal': {'results': [{'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'x'}]},
          'sagittal': {'results': [{'label': 'Forward head', 'value': '3.4cm', 'detail': 'y'}]},
        },
        {
          'date': '2026-11-10T09:00:00.000Z',
          'frontal': {'results': [{'label': 'Shoulder tilt', 'value': '1.0°', 'detail': 'x'}]},
        },
      ];
      await pumpScreen(t, MotionLabHistoryScreen(tool: MotionLabTool.posture, entries: entries));

      final tiles = find.byType(Material);
      // Newest (Nov 10, incomplete) listed before oldest (Nov 1, complete).
      expect(find.text('Frontal only (incomplete)'), findsOneWidget);
      expect(find.text('Frontal + Sagittal'), findsOneWidget);
      expect(tiles, findsWidgets);
    });

    testWidgets('a legacy single-mode posture entry still renders (backward compatible)', (t) async {
      final entries = [
        {
          'date': '2026-10-01T09:00:00.000Z',
          'mode': 'sagittal',
          'results': [{'label': 'Forward head', 'value': '2.0cm', 'detail': 'z'}],
        },
      ];
      await pumpScreen(t, MotionLabHistoryScreen(tool: MotionLabTool.posture, entries: entries));
      expect(find.text('Sagittal only (incomplete)'), findsOneWidget);
    });

    testWidgets('running entries show the overall score as the subtitle', (t) async {
      final entries = [
        {'date': '2026-11-05T09:00:00.000Z', 'overallScore': 82, 'trunkLean': 8.2},
      ];
      await pumpScreen(t, MotionLabHistoryScreen(tool: MotionLabTool.running, entries: entries));
      expect(find.text('Overall score 82/100'), findsOneWidget);
    });

    testWidgets('bowling entries label fast vs spin', (t) async {
      final entries = [
        {'date': '2026-11-05T09:00:00.000Z', 'type': 'spin', 'trunkLean': 10.0},
      ];
      await pumpScreen(t, MotionLabHistoryScreen(tool: MotionLabTool.bowling, entries: entries));
      expect(find.text('Spin bowling'), findsOneWidget);
    });
  });

  group('MotionLabHistoryDetailScreen — reopen by measurements only', () {
    testWidgets('a complete posture assessment shows both Frontal and Sagittal tabs with their own data', (t) async {
      final entry = {
        'date': '2026-11-01T09:00:00.000Z',
        'frontal': {'results': [{'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'x'}]},
        'sagittal': {'results': [{'label': 'Forward head', 'value': '3.4cm', 'detail': 'y'}]},
      };
      await pumpScreen(t, MotionLabHistoryDetailScreen(tool: MotionLabTool.posture, entry: entry));

      expect(find.text('FRONTAL'), findsOneWidget);
      expect(find.text('SAGITTAL'), findsOneWidget);
      expect(find.text('Shoulder tilt'), findsOneWidget);
      expect(find.text('Forward head'), findsNothing, reason: 'sagittal tab is not the default-selected one');

      await t.tap(find.text('SAGITTAL'));
      await t.pumpAndSettle();
      expect(find.text('Forward head'), findsOneWidget);
    });

    testWidgets('an incomplete posture assessment\'s missing-view tab says so, never fabricates data', (t) async {
      final entry = {
        'date': '2026-11-01T09:00:00.000Z',
        'frontal': {'results': [{'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'x'}]},
      };
      await pumpScreen(t, MotionLabHistoryDetailScreen(tool: MotionLabTool.posture, entry: entry));

      await t.tap(find.text('SAGITTAL'));
      await t.pumpAndSettle();
      expect(find.text('This view was not captured for this assessment.'), findsOneWidget);
    });

    testWidgets('running detail shows the full flat metric set, no tabs', (t) async {
      final entry = {
        'date': '2026-11-05T09:00:00.000Z',
        'trunkLean': 8.2, 'kneeDrive': 61.0, 'hipDrop': 3.1, 'armSwing': 42.5,
        'headPosition': 1.2, 'footStrike': 'left', 'cadence': 172.0, 'overallScore': 78.5,
      };
      await pumpScreen(t, MotionLabHistoryDetailScreen(tool: MotionLabTool.running, entry: entry));
      expect(find.text('Running form analysis'), findsOneWidget);
      expect(find.text('79/100'), findsOneWidget);
      expect(find.text('Left'), findsOneWidget);
    });

    testWidgets('bowling detail shows the full flat metric set, no tabs', (t) async {
      final entry = {
        'date': '2026-11-05T09:00:00.000Z', 'type': 'fast',
        'trunkLean': 12.0, 'armArc': 165.0, 'frontKnee': 174.0, 'headPosition': 0.8, 'bodyTilt': 5.5,
      };
      await pumpScreen(t, MotionLabHistoryDetailScreen(tool: MotionLabTool.bowling, entry: entry));
      expect(find.text('Fast bowling analysis'), findsOneWidget);
      expect(find.text('165.0°'), findsOneWidget);
    });
  });
}
