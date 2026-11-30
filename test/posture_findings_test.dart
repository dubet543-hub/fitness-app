// Synthetic-geometry fixtures for the Posture Findings catalogue (PART 9's
// buildable test-fixture requirement — known landmark coordinates at known
// angles, NOT the real-world human-subject validation study PART 9 also
// asks for, which requires actual physiotherapist comparison data this
// suite cannot fabricate).
//
// Note on layering: capture-quality gating (posture_capture_validation.dart)
// is what rejects low-confidence/missing-landmark captures BEFORE a Finding
// is ever computed, in the real app flow. computeFrontalFindings/
// computeSagittalFindings themselves assume that gate has already passed —
// they use landmark likelihood only to set [Finding.confidence], and mark a
// Finding `unavailable` only when a landmark is genuinely absent (not merely
// low-confidence). These tests exercise that layer in isolation.
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:fitness_app/models/motion_lab_models.dart';
import 'package:fitness_app/services/posture_findings.dart';

PoseLandmark _lm(PoseLandmarkType t, double x, double y, {double likelihood = 0.95}) =>
    PoseLandmark(type: t, x: x, y: y, z: 0, likelihood: likelihood);

Finding _find(List<Finding> fs, String id) => fs.firstWhere((f) => f.id == id);

void main() {
  group('computeFrontalFindings — perfectly level/symmetric reference pose', () {
    // A textbook-neutral standing pose: shoulders and hips perfectly
    // horizontal, head centered, knee/ankle straight below hip — every
    // frontal finding should be reported "within reference".
    final pose = Pose(landmarks: {
      PoseLandmarkType.nose: _lm(PoseLandmarkType.nose, 100, 100),
      PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 80, 150),
      PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 120, 150),
      PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 85, 250),
      PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 115, 250),
      PoseLandmarkType.leftKnee: _lm(PoseLandmarkType.leftKnee, 85, 350),
      PoseLandmarkType.rightKnee: _lm(PoseLandmarkType.rightKnee, 115, 350),
      PoseLandmarkType.leftAnkle: _lm(PoseLandmarkType.leftAnkle, 85, 450),
      PoseLandmarkType.rightAnkle: _lm(PoseLandmarkType.rightAnkle, 115, 450),
    });
    final findings = computeFrontalFindings(pose);

    test('head lateral tilt ~0deg, within reference', () {
      final f = _find(findings, 'head_lateral_tilt');
      expect(f.value, closeTo(0, 0.6));
      expect(f.interpretationState, FindingInterpretation.withinReference);
    });

    test('shoulder height asymmetry 0deg, within reference', () {
      final f = _find(findings, 'shoulder_height_asymmetry');
      expect(f.value, closeTo(0, 0.01));
      expect(f.interpretationState, FindingInterpretation.withinReference);
    });

    test('frontal trunk asymmetry ~0deg, within reference, never labelled scoliosis', () {
      final f = _find(findings, 'frontal_trunk_asymmetry');
      expect(f.interpretationState, FindingInterpretation.withinReference);
      expect(f.label.toLowerCase(), isNot(contains('scoliosis')));
      expect(f.interpretationText.toLowerCase(), isNot(contains('scoliosis')));
    });

    test('pelvic obliquity 0deg, within reference', () {
      final f = _find(findings, 'pelvic_obliquity');
      expect(f.value, closeTo(0, 0.01));
      expect(f.interpretationState, FindingInterpretation.withinReference);
    });

    test('frontal knee alignment ~0deg deviation (straight hip-knee-ankle), within reference', () {
      final f = _find(findings, 'frontal_knee_alignment');
      expect(f.value, closeTo(0, 0.6));
      expect(f.interpretationState, FindingInterpretation.withinReference);
      expect(f.referenceSource.toLowerCase(), contains('q-angle'));
    });

    test('foot progression is honestly marked unavailable, not guessed', () {
      final f = _find(findings, 'foot_progression');
      expect(f.interpretationState, FindingInterpretation.unavailable);
      expect(f.value, isNull);
    });
  });

  group('computeFrontalFindings — 45-degree shoulder tilt (known-angle fixture)', () {
    test('shoulder height asymmetry reports ~45deg and flags for review', () {
      final pose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 80, 100),
        PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 120, 140), // dx=40, dy=40 -> 45deg
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 85, 250),
        PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 115, 250),
      });
      final f = _find(computeFrontalFindings(pose), 'shoulder_height_asymmetry');
      expect(f.value, closeTo(45, 0.1));
      expect(f.interpretationState, isNot(FindingInterpretation.withinReference));
    });
  });

  group('computeFrontalFindings — left/right mirrored input stays symmetric', () {
    test('mirroring the x-axis leaves asymmetry MAGNITUDES unchanged', () {
      final pose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 70, 100),
        PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 130, 130),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 85, 250),
        PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 115, 250),
      });
      final mirrored = Pose(landmarks: {
        // Same geometry, reflected: left<->right landmark assignment swapped
        // and x negated around a center, as a front/back camera mirroring
        // would produce.
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 200 - 130, 130),
        PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 200 - 70, 100),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 200 - 115, 250),
        PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 200 - 85, 250),
      });
      final a = _find(computeFrontalFindings(pose), 'shoulder_height_asymmetry');
      final b = _find(computeFrontalFindings(mirrored), 'shoulder_height_asymmetry');
      expect(a.value, closeTo(b.value!, 0.05));
    });
  });

  group('computeFrontalFindings — missing landmarks never fabricate a number', () {
    test('no nose detected -> head lateral tilt is unavailable, not zero', () {
      final pose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 80, 150),
        PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 120, 150),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 85, 250),
        PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 115, 250),
      });
      final f = _find(computeFrontalFindings(pose), 'head_lateral_tilt');
      expect(f.interpretationState, FindingInterpretation.unavailable);
      expect(f.value, isNull);
    });

    test('no knees/ankles detected -> frontal knee alignment is unavailable', () {
      final pose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 80, 150),
        PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 120, 150),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 85, 250),
        PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 115, 250),
      });
      final f = _find(computeFrontalFindings(pose), 'frontal_knee_alignment');
      expect(f.interpretationState, FindingInterpretation.unavailable);
    });
  });

  group('computeFrontalFindings — low-confidence landmarks lower confidence, not correctness', () {
    test('low likelihood -> confidence low, value still computed (gate happens upstream)', () {
      final pose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 80, 150, likelihood: 0.3),
        PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 120, 150, likelihood: 0.3),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 85, 250, likelihood: 0.3),
        PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 115, 250, likelihood: 0.3),
      });
      final f = _find(computeFrontalFindings(pose), 'shoulder_height_asymmetry');
      expect(f.confidence, FindingConfidence.low);
      expect(f.value, isNotNull);
    });
  });

  group('computeSagittalFindings — known-angle CVA fixtures', () {
    Pose poseFor({required double dx, required double dy}) => Pose(landmarks: {
          PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 100, 150),
          PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 100, 250),
          PoseLandmarkType.leftKnee: _lm(PoseLandmarkType.leftKnee, 100, 350),
          PoseLandmarkType.leftAnkle: _lm(PoseLandmarkType.leftAnkle, 100, 450),
          PoseLandmarkType.leftEar: _lm(PoseLandmarkType.leftEar, 100 + dx, 150 - dy),
        });

    test('0-degree reference geometry (ear directly above shoulder) -> CVA ~90deg, within reference', () {
      final pose = poseFor(dx: 0, dy: 50); // ear straight up from shoulder: atan2(dy=50,dx=0)=90deg
      final f = _find(computeSagittalFindings(pose), 'craniovertebral_angle');
      expect(f.value, closeTo(90, 0.1));
      expect(f.interpretationState, FindingInterpretation.withinReference);
    });

    test('45-degree geometry -> CVA reports exactly 45deg', () {
      final pose = poseFor(dx: 50, dy: 50);
      final f = _find(computeSagittalFindings(pose), 'craniovertebral_angle');
      expect(f.value, closeTo(45, 0.1));
    });

    test('CVA citation is present and the lack-of-consensus is disclosed honestly', () {
      final pose = poseFor(dx: 50, dy: 50);
      final f = _find(computeSagittalFindings(pose), 'craniovertebral_angle');
      expect(f.referenceSource, isNotEmpty);
      expect(f.referenceSource.toLowerCase(), contains('no single consensus'));
    });

    test('missing ear -> CVA unavailable, never a fabricated angle', () {
      final pose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 100, 150),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 100, 250),
      });
      final f = _find(computeSagittalFindings(pose), 'craniovertebral_angle');
      expect(f.interpretationState, FindingInterpretation.unavailable);
      expect(f.value, isNull);
    });
  });

  group('computeSagittalFindings — left/right side selection is symmetric', () {
    test('right-side-only landmarks produce the same CVA as the equivalent left-side pose', () {
      final leftPose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 100, 150, likelihood: 0.9),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 100, 250, likelihood: 0.9),
        PoseLandmarkType.leftEar: _lm(PoseLandmarkType.leftEar, 130, 110, likelihood: 0.9),
      });
      final rightPose = Pose(landmarks: {
        PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 100, 150, likelihood: 0.9),
        PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 100, 250, likelihood: 0.9),
        PoseLandmarkType.rightEar: _lm(PoseLandmarkType.rightEar, 130, 110, likelihood: 0.9),
      });
      final a = _find(computeSagittalFindings(leftPose), 'craniovertebral_angle');
      final b = _find(computeSagittalFindings(rightPose), 'craniovertebral_angle');
      expect(a.value, closeTo(b.value!, 0.01));
      expect(a.landmarksUsed, contains('leftEar'));
      expect(b.landmarksUsed, contains('rightEar'));
    });
  });

  group('computeSagittalFindings — forbidden-diagnosis language guard', () {
    test('no finding ever claims thoracic kyphosis / lumbar lordosis as a clinical angle', () {
      final pose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 90, 150),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 100, 250),
        PoseLandmarkType.leftKnee: _lm(PoseLandmarkType.leftKnee, 100, 350),
        PoseLandmarkType.leftAnkle: _lm(PoseLandmarkType.leftAnkle, 100, 450),
        PoseLandmarkType.leftEar: _lm(PoseLandmarkType.leftEar, 130, 110),
      });
      for (final f in computeSagittalFindings(pose)) {
        expect(f.label.toLowerCase(), isNot(contains('kyphosis')));
        expect(f.label.toLowerCase(), isNot(contains('lordosis')));
      }
    });

    test('foot arch height is marked unavailable from a side-profile capture, never Pes Planus/Cavus', () {
      final pose = Pose(landmarks: {
        PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 100, 150),
        PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 100, 250),
      });
      final f = _find(computeSagittalFindings(pose), 'foot_arch_height');
      expect(f.interpretationState, FindingInterpretation.unavailable);
      expect(f.label.toLowerCase(), isNot(contains('pes planus')));
      expect(f.label.toLowerCase(), isNot(contains('pes cavus')));
    });
  });

  group('sanity: known 90/180-degree vector geometry via the shared helper pattern', () {
    // Not a Finding test — a direct sanity check that atan2-based angle math
    // (the same pattern every finding above uses) behaves as expected at
    // textbook reference angles, independent of landmark wiring.
    test('atan2(dy,dx) reference table', () {
      expect(atan2(0, 1) * 180 / pi, closeTo(0, 1e-9));
      expect(atan2(1, 1) * 180 / pi, closeTo(45, 1e-9));
      expect(atan2(1, 0) * 180 / pi, closeTo(90, 1e-9));
    });
  });
}
