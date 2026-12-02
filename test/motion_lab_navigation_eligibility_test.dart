// Verification for Step 19C.10 — widget-level coverage of the shared
// eligibility gate at both Motion Lab navigation entry points (ExploreTab,
// PlayerDashboardScreen), with the server rollout flag turned on. Covers
// items 12-18 from the brief's required test list; items 1-11, 19, 20 are
// covered at the controller-unit level in
// test/motion_lab_eligibility_controller_test.dart.

import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/api_service.dart';
import 'package:fitness_app/screens/explore_tab.dart';
import 'package:fitness_app/screens/player_dashboard_screen.dart';
import 'package:fitness_app/services/entitlements.dart';
import 'package:fitness_app/services/local_log_store.dart';

Future<T> withMockHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request) handler,
) {
  return http.runWithClient(body, () => MockClient(handler));
}

http.Response jsonResponse(Object body, int status) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  setUp(() {
    EntitlementsService.debugOverride = EntitlementsService.allFeaturesForTesting();
    AppConfig.debugSet('MOTION_LAB_SERVER_ELIGIBILITY', 'true');
    // ExploreTab only shows the Posture/Running/Bowling tiles at all (vs.
    // its "coming soon" panel) for the Play Store review allowlist email —
    // see explore_tab.dart's _bioLabOpen. Unrelated to this test's actual
    // subject (eligibility gating), so seeded purely to reach the tiles.
    SharedPreferences.setMockInitialValues({
      'sc_user': '{"id":"u1","name":"Reviewer","email":"playreview@solidcoreats.com","role":"athlete"}',
    });
    LocalLogStore.setCurrentAccount('athlete-nav-eligibility-test');
  });

  tearDown(() {
    EntitlementsService.debugOverride = null;
    AppConfig.debugSet('MOTION_LAB_SERVER_ELIGIBILITY', null);
  });

  Future<void> pumpExplore(WidgetTester t) async {
    t.view.physicalSize = const Size(390, 1600);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: ExploreTab()));
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> pumpDashboard(WidgetTester t) async {
    t.view.physicalSize = const Size(390, 1600);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: PlayerDashboardScreen(initialTab: 0)));
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 50));
  }

  group('Item 13: ExploreTab navigation', () {
    testWidgets('server-eligible posture tile navigates through', (t) async {
      await withMockHttp(() async {
        await pumpExplore(t);
        await t.tap(find.text('Posture'));
        await t.pumpAndSettle();
        expect(find.text('Posture setup guide'), findsOneWidget);
      }, (req) async => jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200));
    });

    testWidgets('server-denied posture tile does not navigate, shows a message instead', (t) async {
      await withMockHttp(() async {
        await pumpExplore(t);
        await t.tap(find.text('Posture'));
        await t.pumpAndSettle();
        expect(find.text('Posture setup guide'), findsNothing);
        expect(find.text('Not included in your current plan.'), findsOneWidget);
      }, (req) async => jsonResponse({'tool': 'posture', 'eligible': false, 'reasonCode': 'SUBSCRIPTION_REQUIRED'}, 200));
    });
  });

  group('Item 14: PlayerDashboardScreen navigation', () {
    testWidgets('server-eligible posture "Run" button navigates through', (t) async {
      await withMockHttp(() async {
        await pumpDashboard(t);
        await t.tap(find.text('Run postural analysis'));
        await t.pumpAndSettle();
        expect(find.text('Posture setup guide'), findsOneWidget);
      }, (req) async => jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200));
    });

    testWidgets('server-denied posture "Run" button does not navigate', (t) async {
      await withMockHttp(() async {
        await pumpDashboard(t);
        await t.tap(find.text('Run postural analysis'));
        await t.pumpAndSettle();
        expect(find.text('Posture setup guide'), findsNothing);
      }, (req) async => jsonResponse({'tool': 'posture', 'eligible': false, 'reasonCode': 'RELEASE_HELD_BACK'}, 200));
    });
  });

  group('Items 15-17: Running and Bowling entry (ExploreTab)', () {
    testWidgets('a server denial blocks Running the same way it blocks Posture', (t) async {
      await withMockHttp(() async {
        await pumpExplore(t);
        await t.tap(find.text('Running'));
        await t.pumpAndSettle();
        expect(find.text('Record a 10-second running session from the side view'), findsNothing);
      }, (req) async => jsonResponse({'tool': 'running', 'eligible': false, 'reasonCode': 'COOLDOWN_ACTIVE'}, 200));
    });

    testWidgets('a server allow lets Bowling navigate through', (t) async {
      await withMockHttp(() async {
        await pumpExplore(t);
        await t.tap(find.text('Bowling'));
        await t.pumpAndSettle();
        expect(find.text('Select bowling type'), findsOneWidget);
      }, (req) async => jsonResponse({'tool': 'bowling', 'eligible': true, 'reasonCode': 'OK'}, 200));
    });
  });

  group('Item 18: no direct-navigation bypass', () {
    testWidgets('the camera/analysis screen never renders while a server denial is pending or final', (t) async {
      await withMockHttp(() async {
        await pumpExplore(t);
        await t.tap(find.text('Posture'));
        // Pump a few frames WITHOUT settling, to also check the in-flight
        // moment, not only the final state.
        await t.pump(const Duration(milliseconds: 10));
        expect(find.text('Posture setup guide'), findsNothing);
        await t.pumpAndSettle();
        expect(find.text('Posture setup guide'), findsNothing, reason: 'the denial is final, never a bypassable transient state');
      }, (req) async => jsonResponse({'tool': 'posture', 'eligible': false, 'reasonCode': 'SUBSCRIPTION_REQUIRED'}, 200));
    });
  });

  group('Item 12: rapid repeated taps', () {
    testWidgets('a second tap while a check is already in flight does not fire a second request', (t) async {
      int requestCount = 0;
      await withMockHttp(() async {
        await pumpExplore(t);
        // ExploreTab's own lock-state load (now server-primary) fires its
        // own requests on init — not the thing under test here, so the
        // counter only starts once that's settled and the tiles are
        // tappable.
        requestCount = 0;
        // Two taps in immediate succession, before the first request's
        // response has had a chance to arrive. Denied (a non-cooldown
        // reason) so the success path's own post-navigation reload never
        // fires and can't inflate the count being checked here.
        await t.tap(find.text('Posture'));
        await t.tap(find.text('Posture'));
        await t.pumpAndSettle();
        expect(requestCount, 1, reason: 'the second tap must be ignored while the first check is still in flight');
      }, (req) async {
        requestCount++;
        await Future.delayed(const Duration(milliseconds: 30));
        return jsonResponse({'tool': 'posture', 'eligible': false, 'reasonCode': 'SUBSCRIPTION_REQUIRED'}, 200);
      });
    });
  });
}
