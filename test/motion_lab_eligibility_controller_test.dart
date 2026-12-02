// Verification for Step 19C.10 — the shared Motion Lab eligibility
// controller. Covers items 1-10, 19, 20 from the brief's required test
// list; ExploreTab/PlayerDashboardScreen navigation and rapid-tap/account-
// switch widget behaviour are covered separately (see
// test/motion_lab_navigation_eligibility_test.dart).

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/api_service.dart';
import 'package:fitness_app/models/motion_lab_models.dart';
import 'package:fitness_app/services/local_log_store.dart';
import 'package:fitness_app/services/motion_lab_eligibility_controller.dart';

Future<T> withMockHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request) handler,
) {
  return http.runWithClient(body, () => MockClient(handler));
}

http.Response jsonResponse(Object body, int status) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'sc_token': 'test-jwt'});
    LocalLogStore.setCurrentAccount('athlete-eligibility-controller-test');
  });

  tearDown(() {
    AppConfig.debugSet('MOTION_LAB_SERVER_ELIGIBILITY', null);
  });

  group('Server is unconditional (the rollout flag is no longer read)', () {
    test('the server is consulted even with the flag off — it is the primary source now, not opt-in', () async {
      AppConfig.debugSet('MOTION_LAB_SERVER_ELIGIBILITY', null);
      bool networkCalled = false;
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture,
          isLocalLocked: () async => false,
          localNextAvailable: () async => null,
        ),
        (req) async { networkCalled = true; return jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200); },
      );
      expect(result.allowed, true);
      expect(networkCalled, true, reason: 'server-as-source-of-truth: the flag no longer gates this call');
    });

    test('a local cooldown alone, with the server unreachable, still blocks (local is the offline fallback)', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture,
          isLocalLocked: () async => true,
          localNextAvailable: () async => DateTime.now().add(const Duration(days: 5)),
        ),
        (req) async => throw Exception('Connection refused'),
      );
      expect(result.allowed, false);
      expect(result.decision, MotionLabGateDecision.localCooldown);
    });
  });

  group('Rollout flag on — server consulted', () {
    setUp(() => AppConfig.debugSet('MOTION_LAB_SERVER_ELIGIBILITY', 'true'));

    test('item 1: an eligible account is allowed', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200),
      );
      expect(result.allowed, true);
    });

    test('item 2: release-holdback denial', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => jsonResponse({'tool': 'posture', 'eligible': false, 'reasonCode': 'RELEASE_HELD_BACK'}, 200),
      );
      expect(result.allowed, false);
      expect(result.decision, MotionLabGateDecision.serverDenied);
      expect(result.reasonCode, MotionLabReasonCode.releaseHeldBack);
    });

    test('item 3: a review-account allowance (server returns eligible)', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200),
      );
      expect(result.allowed, true);
    });

    test('item 4: subscription denial', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => jsonResponse({'tool': 'posture', 'eligible': false, 'reasonCode': 'SUBSCRIPTION_REQUIRED'}, 200),
      );
      expect(result.allowed, false);
      expect(result.reasonCode, MotionLabReasonCode.subscriptionRequired);
    });

    test('items 5 & 7: active cooldown denial carries nextAvailableAt for display', () async {
      final next = DateTime.parse('2026-12-02T12:00:00.000Z');
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => jsonResponse(
            {'tool': 'posture', 'eligible': false, 'reasonCode': 'COOLDOWN_ACTIVE', 'nextAvailableAt': next.toIso8601String()}, 200),
      );
      expect(result.allowed, false);
      expect(result.decision, MotionLabGateDecision.serverDenied);
      expect(result.nextAvailableAt, next);
    });

    test('item 6: an expired cooldown is allowed', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200),
      );
      expect(result.allowed, true);
    });

    test('item 8: offline/unreachable backend fails CLOSED, never silently allows', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => throw Exception('Connection refused'),
      );
      expect(result.allowed, false);
      expect(result.decision, MotionLabGateDecision.serverUnavailable);
    });

    test('item 9: a 500 server error fails closed', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => http.Response('Internal Server Error', 500),
      );
      expect(result.allowed, false);
      expect(result.decision, MotionLabGateDecision.serverUnavailable);
    });

    test('item 10: an expired JWT (401) fails closed, with a clear message', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => jsonResponse({'error': 'Invalid or expired token'}, 401),
      );
      expect(result.allowed, false);
      expect(result.decision, MotionLabGateDecision.serverUnavailable);
      expect(MotionLabEligibilityController.messageFor(result), isNotEmpty);
    });

    test('item 19 (superseded): a local cooldown stricter than the server no longer blocks — the server wins', () async {
      // Server-as-source-of-truth: a stale/stricter LOCAL cooldown must
      // never override a server that says this account is actually
      // eligible — local is only ever a fallback for when the server
      // can't be reached, never a veto over it.
      bool networkCalled = false;
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture,
          isLocalLocked: () async => true, // local (stale) says locked
          localNextAvailable: () async => DateTime.now().add(const Duration(days: 3)),
        ),
        (req) async { networkCalled = true; return jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200); },
      );
      expect(result.allowed, true, reason: 'the server is primary and is consulted first — it overrides a stale local lock');
      expect(networkCalled, true);
    });

    test('item 20: a backend denial overrides local permission', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture,
          isLocalLocked: () async => false, // local says allowed
          localNextAvailable: () async => null,
        ),
        (req) async => jsonResponse({'tool': 'posture', 'eligible': false, 'reasonCode': 'COOLDOWN_ACTIVE'}, 200),
      );
      expect(result.allowed, false, reason: 'the server denial must win even though the local check passed');
    });

    test('an unrecognised reason code still fails closed with a sensible fallback message', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async => jsonResponse({'tool': 'posture', 'eligible': false, 'reasonCode': 'SOMETHING_NEW'}, 200),
      );
      expect(result.allowed, false);
      expect(MotionLabEligibilityController.messageFor(result), isNotEmpty);
    });

    test('item 11: an account switch while the request is in flight discards the stale response', () async {
      final result = await withMockHttp(
        () => MotionLabEligibilityController.check(
          tool: MotionLabTool.posture, isLocalLocked: () async => false, localNextAvailable: () async => null),
        (req) async {
          // Simulates a sign-out/sign-in happening while this request is
          // still outstanding — the eventual answer is about whichever
          // account was signed in when the request started, which is no
          // longer the one now signed in.
          LocalLogStore.setCurrentAccount('a-completely-different-athlete');
          return jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200);
        },
      );
      expect(result.allowed, false,
          reason: 'an eligible answer for the WRONG account must never be applied as a real decision');
      expect(result.decision, MotionLabGateDecision.serverUnavailable);
    });
  });
}
