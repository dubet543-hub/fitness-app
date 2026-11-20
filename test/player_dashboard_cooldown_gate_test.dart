// Verification for Stage 4 (Step 19C.6, "Server-Backed Eligibility in
// Flutter") — confirms PlayerDashboardScreen's "Run" shortcuts now check
// the same local 14-day cooldown explore_tab.dart's own tiles already
// enforce, closing the gap where this dashboard path used to skip straight
// to the subscription-plan check (FeatureGate.push) with no cooldown check
// at all. This is a LOCAL convenience check only — see the report's Stage 4
// section for why the real enforcement is, and must remain, server-side.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/screens/player_dashboard_screen.dart';
import 'package:fitness_app/services/local_log_store.dart';
import 'package:fitness_app/services/entitlements.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    EntitlementsService.debugOverride = EntitlementsService.allFeaturesForTesting();
  });

  tearDown(() {
    EntitlementsService.debugOverride = null;
  });

  Future<void> pumpDashboard(WidgetTester t) async {
    t.view.physicalSize = const Size(390, 1600);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: PlayerDashboardScreen(initialTab: 0)));
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 50));
  }

  testWidgets('a recent (locked) posture result shows the cooldown sheet, not the camera screen', (t) async {
    SharedPreferences.setMockInitialValues({});
    LocalLogStore.setCurrentAccount('athlete-dashboard-gate-test');
    await LocalLogStore.addPostureEntry({
      'date': DateTime.now().subtract(const Duration(days: 2)).toIso8601String(),
      'mode': 'frontal',
      'results': [
        {'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'Within normal range'},
      ],
    });

    await pumpDashboard(t);

    expect(find.text('Run postural analysis'), findsOneWidget);
    await t.tap(find.text('Run postural analysis'));
    await t.pumpAndSettle();

    expect(find.text('Tool locked'), findsOneWidget,
        reason: 'the dashboard shortcut must enforce the same cooldown explore_tab.dart does');
    // Never actually navigated to the capture screen.
    expect(find.text('Select posture mode'), findsNothing);
  });

  testWidgets('no prior result (never locked) navigates straight through, no sheet', (t) async {
    SharedPreferences.setMockInitialValues({});
    LocalLogStore.setCurrentAccount('athlete-dashboard-gate-test-2');

    await pumpDashboard(t);

    expect(find.text('No posture result yet'), findsOneWidget);
    await t.tap(find.text('Run postural analysis'));
    await t.pumpAndSettle();

    expect(find.text('Tool locked'), findsNothing);
  });

  testWidgets('a result older than 14 days (expired cooldown) navigates straight through', (t) async {
    SharedPreferences.setMockInitialValues({});
    LocalLogStore.setCurrentAccount('athlete-dashboard-gate-test-3');
    await LocalLogStore.addPostureEntry({
      'date': DateTime.now().subtract(const Duration(days: 20)).toIso8601String(),
      'mode': 'frontal',
      'results': [
        {'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'Within normal range'},
      ],
    });

    await pumpDashboard(t);

    await t.tap(find.text('Run postural analysis'));
    await t.pumpAndSettle();

    expect(find.text('Tool locked'), findsNothing);
  });
}
