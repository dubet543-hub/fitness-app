// Verifies the Body Composition formula-versioning/snapshot fix:
//   - A NEW save freezes its complete computed result (not just raw inputs).
//   - Reopening history reads that frozen snapshot back VERBATIM — it must
//     never be recalculated, even if it disagrees with what the formula
//     currently in the binary would compute for the same inputs. That
//     disagreement is exactly what the first test below forces, to prove
//     the displayed number really did come from storage and not a live
//     recompute.
//   - A legacy entry (raw inputs only, saved before snapshotting existed)
//     still opens without crashing and is honestly labelled, never silently
//     presented as if it were a verified historical result.
//
// Also verifies the server-as-source-of-truth read path added to
// _loadHistory(): there is no reachable server in this test environment, so
// every test here exercises the offline-fallback branch (the same thing
// the pre-existing network-dependent sync call already did) — reading
// LocalLogStore exactly as before. The test below additionally asserts the
// offline indicator this fallback must now surface.
//
// Widget-level, not unit-level: _BCA/_compute/_bcaFromEntry are private to
// body_composition_screen.dart (Dart library privacy is per-file), so these
// drive the real screen and assert on rendered text — the same technique
// test/training_load_screen_test.dart already uses for this screen's sibling.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/screens/body_composition_screen.dart';
import 'package:fitness_app/services/entitlements.dart';
import 'package:fitness_app/services/local_log_store.dart';

void main() {
  setUp(() {
    // Bypasses FeatureGuard's network-backed entitlement check, which would
    // otherwise show a locked/paywall screen in this offline test
    // environment instead of the real Body Composition content.
    EntitlementsService.debugOverride = EntitlementsService.allFeaturesForTesting();
    LocalLogStore.setCurrentAccount('test-athlete-1');
  });
  tearDown(() {
    EntitlementsService.debugOverride = null;
    LocalLogStore.setCurrentAccount(null);
  });

  Future<void> pumpScreen(WidgetTester t) async {
    await t.pumpWidget(const MaterialApp(home: BodyCompositionScreen()));
    // submitBodyComposition's network call fails fast in this environment
    // (no server reachable) and is caught internally — pumpAndSettle still
    // needs a bounded duration since the underlying http client's own
    // timeout is longer than a default settle would tolerate.
    await t.pumpAndSettle(const Duration(seconds: 2));
  }

  // A deliberately-implausible snapshot: these derived numbers could never
  // actually come from weight=80/height=180/neck=38/abdomen=90 under the
  // real formula (which yields a bf% nowhere near 12.3 for this input) —
  // chosen precisely so that if the screen ever recomputed instead of
  // reading the snapshot back, a different number would render and the
  // test would fail.
  Map<String, dynamic> frozenSnapshotEntry({String formulaVersion = 'test-legacy-formula-v0'}) => {
        'date': DateTime(2026, 1, 1).toIso8601String(),
        'isMale': true,
        'weight': 80.0, 'height': 180.0, 'neck': 38.0, 'abdomen': 90.0,
        'bfPercent': 12.3, 'bfKg': 1.0, 'lbm': 2.0,
        'bmc': 3.0, 'lst': 4.0, 'tsm': 5.0,
        'essentialOrgans': 6.0, 'skinConnective': 7.0, 'nonMuscleFluid': 8.0,
        'asm': 9.0, 'axial': 10.0,
        'smmPercent': 11.0, 'smi': 12.0, 'relativeAsm': 13.0,
        'mbr': 14.0, 'ffmi': 15.0,
        'appendicularToTotal': 16.0, 'axialToTotal': 17.0,
        'formulaVersion': formulaVersion,
        'calculatedAt': DateTime(2026, 1, 1).toIso8601String(),
      };

  testWidgets(
      'a frozen snapshot renders its stored bfPercent verbatim, never recalculated under the current formula',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    await LocalLogStore.addBcaEntry(frozenSnapshotEntry());

    await pumpScreen(t);

    expect(find.text('12.3%', findRichText: true), findsWidgets,
        reason: 'the exact frozen bfPercent must be shown, not a value freshly computed from the raw inputs');
    // Not labelled legacy: this entry DOES carry a complete, verified snapshot.
    expect(find.textContaining('Legacy / Formula version unknown'), findsNothing);
  });

  testWidgets(
      'formulaVersion survives a save -> reload round trip unchanged',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    await LocalLogStore.addBcaEntry(frozenSnapshotEntry(formulaVersion: kBodyCompFormulaVersion));

    final history = await LocalLogStore.bcaHistory();
    expect(history.single['formulaVersion'], kBodyCompFormulaVersion);

    await pumpScreen(t);
    expect(find.text('12.3%', findRichText: true), findsWidgets);
  });

  testWidgets(
      'a legacy entry (raw inputs only, no snapshot) still opens and is honestly labelled',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    await LocalLogStore.addBcaEntry({
      'date': DateTime(2025, 6, 1).toIso8601String(),
      'isMale': true,
      'weight': 80.0, 'height': 180.0, 'neck': 38.0, 'abdomen': 90.0,
      // No computed fields and no formulaVersion at all — exactly what a
      // pre-fix local history entry looks like.
    });

    await pumpScreen(t);

    // Readable: some bf% renders (the live recompute), not a crash/blank
    // screen — asserting only that the legacy label is present, since the
    // exact recomputed number depends on the live formula and isn't the
    // point of this test.
    expect(find.textContaining('Legacy / Formula version unknown'), findsOneWidget);
  });

  testWidgets(
      'a partial/malformed legacy entry (missing abdomen) does not crash the screen',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    await LocalLogStore.addBcaEntry({
      'date': DateTime(2025, 6, 1).toIso8601String(),
      'isMale': true,
      'weight': 80.0, 'height': 180.0, 'neck': 38.0, 'abdomen': 10.0, // abdomen <= neck: _compute() rejects
    });

    await pumpScreen(t);

    // _bcaFromEntry's fallback _compute() returns null for invalid
    // geometry; the screen must still render (empty-state), never throw.
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'when the server is unreachable, falls back to on-device history and says so',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    await LocalLogStore.addBcaEntry(frozenSnapshotEntry());

    await pumpScreen(t);

    // No server is reachable in this test environment, so _loadHistory()
    // must have taken its catch-and-fall-back branch — the local entry
    // still renders (same assertion as the first test above) and the
    // offline indicator is shown rather than silently hidden.
    expect(find.text('12.3%', findRichText: true), findsWidgets);
    expect(find.textContaining("couldn't reach the server"), findsOneWidget);
  });
}
