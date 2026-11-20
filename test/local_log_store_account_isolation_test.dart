// Verification for "Resolve LocalLogStore Account Isolation" — the account-
// scoping foundation added to LocalLogStore ahead of connecting Posture,
// Running and Bowling to the MongoDB-backed API. No screen is touched by
// this suite; it drives LocalLogStore directly, the same way
// auth_screen.dart's real sign-in/sign-out/session-restore code does via
// LocalLogStore.setCurrentAccount(...).
//
// Plain `test()`, not `testWidgets()` — this is pure storage logic with no
// widget tree involved.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/services/local_log_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LocalLogStore.setCurrentAccount(null);
  });

  group('Cross-account isolation (Phase 6, items 1-6)', () {
    test('Account A creates an assessment, signs out, Account B cannot read it, '
        'A signs back in and retrieves its own record', () async {
      // 1. Account A creates an assessment.
      LocalLogStore.setCurrentAccount('account-A');
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-01T10:00:00.000Z',
        'mode': 'frontal',
        'results': [
          {'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'Within normal range'},
        ],
      });
      expect((await LocalLogStore.postureHistory()).length, 1);

      // 2. Account A signs out.
      LocalLogStore.setCurrentAccount(null);

      // 3. Account B signs in.
      LocalLogStore.setCurrentAccount('account-B');

      // 4. Account B cannot read Account A's assessments.
      expect(await LocalLogStore.postureHistory(), isEmpty);

      // 5. Account B cannot modify Account A's data: B adding its own entry
      // must never land in A's bucket.
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-02T10:00:00.000Z',
        'mode': 'sagittal',
        'results': [
          {'label': 'Pelvic tilt', 'value': '4.0°', 'detail': 'Mild anterior tilt'},
        ],
      });
      expect((await LocalLogStore.postureHistory()).length, 1); // only B's own

      // 6. Account A signs in again and retrieves its own record, undisturbed.
      LocalLogStore.setCurrentAccount('account-A');
      final aHistory = await LocalLogStore.postureHistory();
      expect(aHistory.length, 1);
      expect(aHistory.single['mode'], 'frontal');
    });
  });

  group('Legacy data preservation (Phase 6, items 7-9)', () {
    test('legacy unscoped history remains preserved and is not shown to any account',
        () async {
      // Seed the OLD, unscoped key directly, as if this were a real device
      // upgrading from before account-scoping existed.
      SharedPreferences.setMockInitialValues({
        'posture_history_json': '[{"date":"2026-01-01T00:00:00.000Z",'
            '"mode":"frontal","results":[{"label":"x","value":"1","detail":"y"}]}]',
      });

      // 7. Legacy unscoped history remains preserved.
      final legacy = await LocalLogStore.legacyUnscopedPostureHistory();
      expect(legacy.length, 1);

      // 8. It is not shown to any signed-in account, old or new.
      LocalLogStore.setCurrentAccount('some-account');
      expect(await LocalLogStore.postureHistory(), isEmpty);

      // 9. A new record saved by a real account never enters the global
      // legacy bucket — the legacy data must be exactly unchanged afterward.
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-03T00:00:00.000Z',
        'mode': 'frontal',
        'results': [
          {'label': 'a', 'value': '1', 'detail': 'b'},
        ],
      });
      final legacyAfter = await LocalLogStore.legacyUnscopedPostureHistory();
      expect(legacyAfter.length, 1, reason: 'the legacy bucket must be untouched');
      expect(legacyAfter.single['date'], '2026-01-01T00:00:00.000Z');
    });
  });

  group('Fail-safe on missing identity (Phase 6, item 10)', () {
    test('no account set: reading history throws rather than falling back to global storage',
        () {
      expect(() => LocalLogStore.postureHistory(), throwsStateError);
      expect(() => LocalLogStore.runningHistory(), throwsStateError);
      expect(() => LocalLogStore.bowlingHistory(), throwsStateError);
      expect(() => LocalLogStore.bcaHistory(), throwsStateError);
    });

    test('no account set: writing history throws rather than falling back to global storage',
        () {
      expect(
        () => LocalLogStore.addPostureEntry({'date': '2026-01-01T00:00:00.000Z', 'mode': 'frontal', 'results': []}),
        throwsStateError,
      );
    });

    test('a blank or whitespace-only account id is treated as no account, not a valid id',
        () {
      LocalLogStore.setCurrentAccount('   ');
      expect(LocalLogStore.debugCurrentAccount, isNull);
      expect(() => LocalLogStore.postureHistory(), throwsStateError);

      LocalLogStore.setCurrentAccount('');
      expect(LocalLogStore.debugCurrentAccount, isNull);
    });

    test('a valid id is trimmed and accepted', () {
      LocalLogStore.setCurrentAccount('  account-A  ');
      expect(LocalLogStore.debugCurrentAccount, 'account-A');
    });
  });

  group('Idempotency keys across app restart (Phase 6, item 11)', () {
    test('deferred: no pending-upload/idempotency mechanism exists yet in this phase', () {
      // Step 19C.4B/4C's save-flow and pending-upload queue (where a stable
      // idempotency key would need to survive a restart) have not been
      // built yet — this phase is local-storage isolation only, and
      // explicitly must not connect any save flow (see the brief's
      // "Implementation scope"). Nothing to test until that queue exists;
      // tracked as a dependency for the Posture integration phase.
    }, skip: 'No pending-upload/idempotency mechanism exists yet — deferred to the Posture save-flow phase.');
  });

  group('Cooldown protection is not silently weakened (Phase 6, item 12)', () {
    test(
      'documented, visible side effect: an account with pre-existing LEGACY history '
      'reads as un-locked locally once scoping takes effect, because the scoped '
      'history starts empty — this is intentionally surfaced here, not hidden, '
      'per the report\'s Phase 4 finding (legacy local cooldown dates cannot be '
      'carried forward without auto-attributing ambiguous data to whoever is '
      'currently signed in, which is explicitly forbidden)',
      () async {
        SharedPreferences.setMockInitialValues({
          // A legacy entry dated only 2 days ago — under the OLD, global-key
          // behaviour this would still be well within the 14-day lock.
          'posture_history_json': '[{"date":"${DateTime.now().subtract(const Duration(days: 2)).toIso8601String()}",'
              '"mode":"frontal","results":[{"label":"x","value":"1","detail":"y"}]}]',
        });
        LocalLogStore.setCurrentAccount('account-with-legacy-history');

        // The scoped history (what postureLocked() actually consults) is
        // empty for this account — it was never told this legacy entry is
        // its own — so the LOCAL gate reads as unlocked.
        expect(await LocalLogStore.postureHistory(), isEmpty);
        expect(await LocalLogStore.postureLocked(), false);

        // The legacy entry itself is untouched and still visible through
        // the explicit legacy accessor — it was not deleted, only hidden
        // from the normal, scoped read path.
        expect((await LocalLogStore.legacyUnscopedPostureHistory()).length, 1);
      },
    );
  });

  group('Safe sign-out (Phase 5)', () {
    test('clearAccountSwitchState resets consent and the recovery gate, '
        'without touching account-scoped history', () async {
      SharedPreferences.setMockInitialValues({
        'consent_daily_logs': true,
        'consent_camera_features': false,
        'consent_body_composition': true,
      });
      LocalLogStore.setCurrentAccount('account-A');
      await LocalLogStore.markRecoveryLogged();
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-01T00:00:00.000Z', 'mode': 'frontal', 'results': [],
      });

      await LocalLogStore.clearAccountSwitchState();

      expect(await LocalLogStore.dailyLogsConsent(), false, reason: 'back to the explicit-opt-in default');
      expect(await LocalLogStore.cameraConsent(), true, reason: 'back to its own default');
      expect(await LocalLogStore.bcaConsent(), false);
      expect(await LocalLogStore.recoveryLoggedToday(), false);
      // The account's own assessment history is untouched by a sign-out.
      expect((await LocalLogStore.postureHistory()).length, 1);
    });
  });
}
