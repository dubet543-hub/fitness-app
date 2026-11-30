// Synthetic-geometry tests for lib/services/bowling_findings.dart. These are
// NOT a real-world human-subject validation study (see that file's header
// and the session's final report for what real expert validation still
// requires) — they verify the computation logic itself against known,
// constructed inputs: a clean periodic bowling-like arm-arc sequence, a
// near-static (non-bowling) sequence, missing-landmark inputs, and the
// critical "never a legal/illegal verdict" guarantee.

import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/services/bowling_findings.dart';
import 'package:fitness_app/models/motion_lab_models.dart';

void main() {
  group('computeBowlingFindings', () {
    test('a clean bowling-like sequence produces measured, non-fabricated findings', () {
      // A simple periodic arm-arc sweep from low (down by the side) to a
      // known peak, mimicking one delivery — not real captured data, a
      // constructed sequence with a KNOWN peak value.
      final armArcs = [0.0, 10.0, 25.0, 45.0, 60.0, 50.0, 20.0];
      final trunkLeans = [12.0, 14.0, 16.0, 18.0, 17.0, 15.0, 13.0];
      final frontKnees = [170.0, 168.0, 165.0, 160.0, 158.0, 162.0, 167.0];
      final headPositions = [4.0, 4.5, 5.0, 5.5, 5.0, 4.5, 4.0];
      final bodyTilts = [12.0, 13.0, 14.0, 15.0, 14.0, 13.0, 12.0];
      final elbowAngles = [150.0, 140.0, 130.0, 120.0, 125.0, 135.0, 145.0];

      final findings = computeBowlingFindings(
        bowlingTypeLabel: 'fast',
        trunkLeans: trunkLeans,
        armArcs: armArcs,
        frontKnees: frontKnees,
        headPositions: headPositions,
        bodyTilts: bodyTilts,
        elbowAngles: elbowAngles,
      );

      final arm = findings.firstWhere((f) => f.id == 'bowling_arm_elevation');
      expect(arm.value, closeTo(armArcs.reduce((a, b) => a + b) / armArcs.length, 0.001));
      expect(arm.interpretationState, isNot(FindingInterpretation.withinReference));
      expect(arm.interpretationState, isNot(FindingInterpretation.possibleDeviation));

      final trunk = findings.firstWhere((f) => f.id == 'trunk_lateral_flexion');
      expect(trunk.value, isNotNull);
      expect(trunk.referenceSource, isNotEmpty);

      final knee = findings.firstWhere((f) => f.id == 'front_knee_angle');
      expect(knee.value, isNotNull);
      // The old threshold system claimed "high injury risk" below 130° —
      // this knee value (~164°) would have been "Braced/good" under it; the
      // new system must not make any injury-risk claim either way.
      expect(knee.interpretationText.toLowerCase(), isNot(contains('injury')));
      expect(knee.limitations.toLowerCase(), isNot(contains('high injury risk')));
    });

    test('a near-static (non-bowling) sequence still reports — never fabricates a value from nothing', () {
      final findings = computeBowlingFindings(
        bowlingTypeLabel: 'fast',
        trunkLeans: const [],
        armArcs: const [],
        frontKnees: const [],
        headPositions: const [],
        bodyTilts: const [],
        elbowAngles: const [],
      );

      for (final f in findings) {
        expect(f.value, isNull, reason: '${f.id} must not fabricate a value with no input samples');
        expect(f.interpretationState, FindingInterpretation.unavailable);
      }
    });

    test('shoulder-pelvis separation and delivery-event findings are honestly unavailable', () {
      final findings = computeBowlingFindings(
        bowlingTypeLabel: 'spin',
        trunkLeans: [10.0, 12.0],
        armArcs: [20.0, 40.0],
        frontKnees: [150.0, 155.0],
        headPositions: [4.0, 4.5],
        bodyTilts: [10.0, 11.0],
        elbowAngles: [140.0, 130.0],
      );

      for (final id in [
        'shoulder_pelvis_separation',
        'back_foot_contact',
        'front_foot_contact',
        'delivery_stride',
        'ball_release_phase',
        'follow_through',
      ]) {
        final f = findings.firstWhere((f) => f.id == id);
        expect(f.value, isNull);
        expect(f.interpretationState, FindingInterpretation.unavailable);
        expect(f.interpretationText, isNotEmpty);
      }
    });

    test('the elbow-angle finding never carries a legal/illegal verdict', () {
      final findings = computeBowlingFindings(
        bowlingTypeLabel: 'fast',
        trunkLeans: [15.0],
        armArcs: [50.0],
        frontKnees: [160.0],
        headPositions: [5.0],
        bodyTilts: [14.0],
        elbowAngles: [100.0, 110.0, 120.0],
      );

      final elbow = findings.firstWhere((f) => f.id == 'bowling_arm_elbow_angle');
      expect(elbow.value, closeTo(110.0, 0.001));
      expect(elbow.interpretationState, FindingInterpretation.unavailable);
      expect(elbow.interpretationText.toLowerCase(), contains('not an icc legality determination'));

      // Global guarantee: no finding anywhere, for any input, renders a
      // legal/illegal classification.
      for (final f in findings) {
        final haystack = ('${f.label} ${f.interpretationText} ${f.limitations}').toLowerCase();
        expect(haystack, isNot(contains('is legal')));
        expect(haystack, isNot(contains('is illegal')));
        expect(haystack, isNot(matches(RegExp(r'\billegal action\b'))));
      }
    });
  });

  group('elbowAngleForFrame', () {
    test('computes a known 90-degree angle for a simple right-angle arm configuration', () {
      // Shoulder at origin, elbow straight below it, wrist straight to the
      // right of the elbow — a clean geometric right angle at the elbow.
      final angle = elbowAngleForFrame(
        lShoulderX: null, lShoulderY: null,
        rShoulderX: 0, rShoulderY: 0,
        lElbowX: null, lElbowY: null,
        rElbowX: 0, rElbowY: 10,
        // Left wrist present but far lower (higher y), so the right wrist
        // "wins" as the higher/active wrist for this frame.
        lWristX: 0, lWristY: 100,
        rWristX: 10, rWristY: 10,
      );
      expect(angle, closeTo(90.0, 0.01));
    });

    test('returns null when both wrists are missing', () {
      final angle = elbowAngleForFrame(
        lShoulderX: 0, lShoulderY: 0, rShoulderX: 10, rShoulderY: 0,
        lElbowX: 0, lElbowY: 10, rElbowX: 10, rElbowY: 10,
        lWristX: null, lWristY: null, rWristX: null, rWristY: null,
      );
      expect(angle, isNull);
    });

    test('returns null when the elbow landmark on the selected arm is missing', () {
      final angle = elbowAngleForFrame(
        lShoulderX: null, lShoulderY: null, rShoulderX: 0, rShoulderY: 0,
        lElbowX: null, lElbowY: null, rElbowX: null, rElbowY: null,
        lWristX: null, lWristY: null, rWristX: 10, rWristY: 10,
      );
      expect(angle, isNull);
    });
  });
}
