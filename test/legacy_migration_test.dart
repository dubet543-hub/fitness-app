// Verification for Stage 3 (Step 19C.5) — the legacy-data classification
// mechanism, exercised as a dry run against seeded fixtures. This is
// classification only: nothing here uploads, deletes, or reassigns any
// record. No real athlete data is touched — everything is seeded fresh
// per test via SharedPreferences.setMockInitialValues.
//
// IMPORTANT FINDING carried from the implementation report (see the final
// report's Stage 3 section for the full explanation): a real upload path
// for migrated legacy content does not exist in this codebase, and
// deliberately was not built in this stage. The existing
// POST /api/motion-lab/assessments always anchors the new cooldown gate to
// the SERVER's "now" at upload time, not to the record's own historical
// assessedAt — correct for a live save (assessedAt always equals "now"
// there) but wrong for a backfilled historical record, which would
// incorrectly push the athlete's cooldown out to "today + 14 days" instead
// of preserving their real, possibly-already-expired, historical window.
// The only way to fix that generically (trusting a client-supplied
// assessedAt for cooldown math) would reopen exactly the bypass the
// current design deliberately avoids, so a separate, specially-trusted
// migration endpoint is a prerequisite this stage does not build. These
// tests therefore cover classification and the stable-key mechanism only.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/services/legacy_migration.dart';
import 'package:fitness_app/models/motion_lab_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Classification rubric', () {
    test('a well-formed legacy posture record classifies as unverifiedOwner, never verifiedOwner', () async {
      SharedPreferences.setMockInitialValues({
        'posture_history_json': '[{"date":"2026-01-01T00:00:00.000Z","mode":"frontal",'
            '"results":[{"label":"x","value":"1","detail":"y"}]}]',
      });
      final report = await LegacyMigrationService.classify();
      final posture = report.byTool[MotionLabTool.posture]!;
      expect(posture.length, 1);
      expect(posture.single.classification, LegacyRecordClassification.unverifiedOwner,
          reason: 'no legacy record carries an owner id, so none can be verified by this classifier alone');
    });

    test('a record with an unparsable date is classified malformed, not silently dropped', () async {
      SharedPreferences.setMockInitialValues({
        'posture_history_json': '[{"date":"not-a-real-date","mode":"frontal","results":[]}]',
      });
      final report = await LegacyMigrationService.classify();
      final posture = report.byTool[MotionLabTool.posture]!;
      expect(posture.length, 1);
      expect(posture.single.classification, LegacyRecordClassification.malformed);
      expect(posture.single.malformedReason, isNotNull);
    });

    test('a record failing the real results-shape validator is malformed, with a specific reason', () async {
      SharedPreferences.setMockInitialValues({
        'running_history_json': '[{"date":"2026-01-01T00:00:00.000Z","trunkLean":8.0}]', // missing most required fields
      });
      final report = await LegacyMigrationService.classify();
      final running = report.byTool[MotionLabTool.running]!;
      expect(running.single.classification, LegacyRecordClassification.malformed);
      expect(running.single.malformedReason, contains('missing'));
    });

    test('an empty legacy history for every tool classifies as a fully empty report', () async {
      SharedPreferences.setMockInitialValues({});
      final report = await LegacyMigrationService.classify();
      expect(report.totalRecords, 0);
      expect(report.countOf(LegacyRecordClassification.unverifiedOwner), 0);
    });

    test('mixed well-formed and malformed records across all three tools are each classified independently', () async {
      SharedPreferences.setMockInitialValues({
        'posture_history_json': '[{"date":"2026-01-01T00:00:00.000Z","mode":"frontal","results":[]}]',
        'running_history_json': '[{"date":"bad-date"}]',
        'bowling_history_json': '[{"date":"2026-01-02T00:00:00.000Z","type":"fast","trunkLean":1,'
            '"armArc":1,"frontKnee":1,"headPosition":1,"bodyTilt":1}]',
      });
      final report = await LegacyMigrationService.classify();
      expect(report.byTool[MotionLabTool.posture]!.single.classification,
          anyOf(LegacyRecordClassification.unverifiedOwner, LegacyRecordClassification.malformed));
      expect(report.byTool[MotionLabTool.running]!.single.classification, LegacyRecordClassification.malformed);
      expect(report.byTool[MotionLabTool.bowling]!.single.classification, LegacyRecordClassification.unverifiedOwner);
      expect(report.totalRecords, 3);
    });
  });

  group('Preservation — classify() never mutates anything', () {
    test('running classify() twice produces identical results and the stored legacy JSON is untouched', () async {
      const seed = '[{"date":"2026-01-01T00:00:00.000Z","mode":"frontal",'
          '"results":[{"label":"x","value":"1","detail":"y"}]}]';
      SharedPreferences.setMockInitialValues({'posture_history_json': seed});
      final first = await LegacyMigrationService.classify();
      final second = await LegacyMigrationService.classify();
      expect(first.totalRecords, second.totalRecords);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('posture_history_json'), seed, reason: 'classification is read-only');
    });
  });

  group('Stable migration identifiers (idempotency across restarts/retries)', () {
    test('the same legacy record produces the same key every time it is computed', () async {
      final entry = {
        'date': '2026-01-01T00:00:00.000Z', 'mode': 'frontal',
        'results': [{'label': 'x', 'value': '1', 'detail': 'y'}],
      };
      final a = LegacyMigrationService.stableMigrationKey(MotionLabTool.posture, entry);
      final b = LegacyMigrationService.stableMigrationKey(MotionLabTool.posture, Map.of(entry));
      expect(a, b, reason: 'simulates re-running the migration after an app restart or interruption');
    });

    test('two different legacy records produce different keys', () async {
      final a = LegacyMigrationService.stableMigrationKey(MotionLabTool.posture,
          {'date': '2026-01-01T00:00:00.000Z', 'mode': 'frontal', 'results': []});
      final b = LegacyMigrationService.stableMigrationKey(MotionLabTool.posture,
          {'date': '2026-01-02T00:00:00.000Z', 'mode': 'sagittal', 'results': []});
      expect(a, isNot(equals(b)));
    });

    test('keys stay within the backend idempotency key length limit (128 chars)', () {
      final key = LegacyMigrationService.stableMigrationKey(MotionLabTool.bowling,
          {'date': '2026-01-01T00:00:00.000Z', 'type': 'fast', 'trunkLean': 1, 'armArc': 1,
           'frontKnee': 1, 'headPosition': 1, 'bodyTilt': 1});
      expect(key.length, lessThanOrEqualTo(128));
    });
  });

  group('Multiple accounts on one device (dry-run simulation)', () {
    test('legacy data is a single, device-wide bucket — classify() has no account concept, by design',
        () async {
      // This is exactly the finding that makes "unverifiedOwner" the only
      // honest classification: the legacy bucket cannot distinguish which
      // of several accounts that have used this device actually produced
      // any given record. Simulating "account switching" here changes
      // nothing about the legacy bucket's content, which is the point.
      SharedPreferences.setMockInitialValues({
        'posture_history_json': '[{"date":"2026-01-01T00:00:00.000Z","mode":"frontal","results":[]}]',
      });
      final beforeSwitch = await LegacyMigrationService.classify();
      // No account-switch API exists for the legacy path — there is
      // nothing to call. The same classify() call is "run" again as if a
      // different account had just signed in; the result is identical,
      // demonstrating the bucket is not attributed to anyone.
      final afterSwitch = await LegacyMigrationService.classify();
      expect(beforeSwitch.totalRecords, afterSwitch.totalRecords);
      expect(beforeSwitch.byTool[MotionLabTool.posture]!.single.classification,
          LegacyRecordClassification.unverifiedOwner);
    });
  });

  group('Migration preview (read-only summary)', () {
    test('an empty device previews as empty', () async {
      SharedPreferences.setMockInitialValues({});
      final preview = await LegacyMigrationService.preview();
      expect(preview.isEmpty, true);
      expect(preview.totalRecords, 0);
    });

    test('counts and per-tool breakdown reflect the underlying classification', () async {
      SharedPreferences.setMockInitialValues({
        'posture_history_json': '[{"date":"2026-01-01T00:00:00.000Z","mode":"frontal","results":[]}]',
        'running_history_json': '[{"date":"bad-date"}]',
        'bowling_history_json': '[{"date":"2026-01-02T00:00:00.000Z","type":"fast","trunkLean":1,'
            '"armArc":1,"frontKnee":1,"headPosition":1,"bodyTilt":1}]',
      });
      final preview = await LegacyMigrationService.preview();
      expect(preview.totalRecords, 3);
      expect(preview.verifiedOwnerCount, 0, reason: 'no real legacy record can be verified by classification alone');
      expect(preview.malformedCount, 1);
      expect(preview.countByTool[MotionLabTool.running], 1);
      expect(preview.countByTool[MotionLabTool.bowling], 1);
    });
  });
}
