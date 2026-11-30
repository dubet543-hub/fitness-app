// Cricket bowling biomechanics terminology/interpretation layer — the
// scientific-accuracy upgrade's replacement for the old fixed 3-tier
// (good/watch/flagged) judgment thresholds that used to live directly in
// lib/bowling_analysis_screen.dart. Those thresholds were invented without a
// citable source and, for front-knee angle and low arm arc specifically,
// asserted "high injury risk" — a claim this app has no basis to make from
// isolated 2D joint angles. This module replaces that with honest,
// source-attributed [Finding]s: most bowling kinematics have, at best, weak
// or contested links to performance/injury in the published literature (see
// each Finding's referenceSource/limitations below), so most are reported as
// `inconclusive` — measured and described, but not classified "good"/"bad".
//
// CRITICAL: this module NEVER produces a legal/illegal bowling-action
// classification. The ICC's 15-degree elbow-extension law requires
// calibrated 3D motion capture in an accredited lab; a single 2D smartphone
// camera cannot replicate that methodology. Any elbow-angle finding here is
// explicitly labelled an exploratory motion estimate, not an ICC
// determination — see [_elbowFinding].

import 'dart:math';

import '../models/motion_lab_models.dart';

double _avg(List<double> l) => l.isEmpty ? 0 : l.reduce((a, b) => a + b) / l.length;

/// Computes the full Finding catalogue for one completed bowling assessment,
/// from the same per-frame aggregate lists already tracked during recording
/// (lib/bowling_analysis_screen.dart's `_trunkLeans`/`_armArcs`/etc.) plus
/// the new `elbowAngles` list added alongside them. Pure function — no
/// camera/pose-detector/BowlingType dependency (kept decoupled from the
/// screen file to avoid a circular import; [bowlingTypeLabel] is a plain
/// 'fast'/'spin' string) — so it's directly unit-testable with synthetic
/// lists (see test/bowling_findings_test.dart).
List<Finding> computeBowlingFindings({
  required String bowlingTypeLabel,
  required List<double> trunkLeans,
  required List<double> armArcs,
  required List<double> frontKnees,
  required List<double> headPositions,
  required List<double> bodyTilts,
  required List<double> elbowAngles,
}) {
  return [
    _trunkLateralFlexionFinding(trunkLeans, bowlingTypeLabel),
    _armElevationFinding(armArcs),
    _frontKneeFinding(frontKnees),
    _headPositionFinding(headPositions),
    _elbowFinding(elbowAngles),
    _shoulderPelvisSeparationFinding(),
    _deliveryEventFinding(
      id: 'back_foot_contact',
      label: 'Back-Foot Contact (BFC)',
    ),
    _deliveryEventFinding(
      id: 'front_foot_contact',
      label: 'Front-Foot Contact (FFC)',
    ),
    _deliveryEventFinding(
      id: 'delivery_stride',
      label: 'Delivery Stride Length',
    ),
    _deliveryEventFinding(
      id: 'ball_release_phase',
      label: 'Ball-Release Phase',
    ),
    _deliveryEventFinding(
      id: 'follow_through',
      label: 'Follow-Through Mechanics',
    ),
  ];
}

Finding _trunkLateralFlexionFinding(List<double> trunkLeans, String bowlingTypeLabel) {
  final value = trunkLeans.isEmpty ? null : _avg(trunkLeans);
  return Finding(
    id: 'trunk_lateral_flexion',
    label: 'Trunk Lateral Flexion',
    view: 'side',
    value: value,
    unit: 'deg',
    interpretationState:
        value == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: value == null
        ? 'No trunk-lean samples were captured in this recording.'
        : 'Average lateral lean of the shoulder-to-hip line through this $bowlingTypeLabel '
            'bowling action. Some studies have found trunk lateral flexion and hip-shoulder '
            'separation associated with higher ball release speed in high-performance '
            'bowlers, though the effect was modest and explained only a small share of '
            'speed variance.',
    formula: 'Angle between the shoulder-midpoint→hip-midpoint line and true vertical, '
        'averaged across all analysed frames.',
    landmarksUsed: const ['leftShoulder', 'rightShoulder', 'leftHip', 'rightHip'],
    referenceSource: 'Middleton KJ, et al. (2016) — trunk lateral flexion and maximum '
        'hip-shoulder separation were significantly associated with ball release velocity '
        'in high-performance bowlers (17 bowlers; combined variables explained ~11% of '
        'velocity variance).',
    limitations: '2D single-camera estimate, not a true 3D trunk angle. No validated '
        'normal/abnormal range exists in the literature — reported as a measurement only, '
        'not a pass/fail classification.',
    confidence: value == null ? FindingConfidence.unavailable : FindingConfidence.moderate,
  );
}

Finding _armElevationFinding(List<double> armArcs) {
  final value = armArcs.isEmpty ? null : _avg(armArcs);
  return Finding(
    id: 'bowling_arm_elevation',
    label: 'Bowling-Arm Elevation',
    view: 'side',
    value: value,
    unit: 'deg (proxy)',
    interpretationState:
        value == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: value == null
        ? 'No wrist-elevation samples were captured in this recording.'
        : 'Peak wrist height relative to the shoulder line and trunk length, expressed as a '
            'pseudo-angle. Higher values indicate a higher-arm ("over the top") action; lower '
            'values indicate a lower, more round-arm action. This is a descriptive measurement, '
            'not a validated predictor of performance or injury.',
    formula: 'arcRatio = (shoulderY − highestWristY) / trunkHeight, scaled ×90 and clamped to '
        '[−20°, 90°] — a geometric elevation RATIO expressed in degree-like units for display, '
        'not a true joint angle (no elbow/shoulder joint angle is computed here).',
    landmarksUsed: const ['leftShoulder', 'rightShoulder', 'leftWrist', 'rightWrist'],
    referenceSource: '',
    limitations: 'This metric does not correspond to a published biomechanical variable — it is '
        'an in-app elevation proxy. No peer-reviewed source was found establishing a specific '
        'elevation value as linked to injury risk; an earlier version of this screen claimed '
        '"high injury risk" for low values without such a source, which has been removed.',
    confidence: value == null ? FindingConfidence.unavailable : FindingConfidence.low,
  );
}

Finding _frontKneeFinding(List<double> frontKnees) {
  final value = frontKnees.isEmpty ? null : _avg(frontKnees);
  return Finding(
    id: 'front_knee_angle',
    label: 'Front (Lead) Knee Angle',
    view: 'side',
    value: value,
    unit: 'deg',
    interpretationState:
        value == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: value == null
        ? 'No front-knee samples were captured in this recording.'
        : 'Average knee angle of the lower (planted) leg through the recorded action, a rough '
            'single-frame proxy for bracing at front-foot contact. Published findings on '
            'whether front-knee extension meaningfully predicts ball speed are mixed, and a '
            'recent 3D motion-analysis study found knee angle at front-foot contact had no '
            'significant influence on ball speed.',
    formula: '3-point angle at the knee (hip–knee–ankle) of whichever leg is lower in frame '
        '(the likely planted/front leg), averaged across all analysed frames.',
    landmarksUsed: const ['leftHip', 'rightHip', 'leftKnee', 'rightKnee', 'leftAnkle', 'rightAnkle'],
    referenceSource: 'Ferdinands RED, et al. (2026, Sensors) — front-leg motion during fast '
        'bowling was dominated by eccentric control, with front-knee angle at front-foot '
        'contact showing no significant relationship to ball release speed; earlier studies '
        'disagreed, with some reporting a significant relationship and others not.',
    limitations: 'Averaged over the whole recording rather than isolated to the true '
        'front-foot-contact instant (no frame-indexed event detection yet — see the '
        'Front-Foot Contact finding). Not used to infer injury risk: the evidence base does '
        'not support a specific "safe" knee-angle threshold from 2D video.',
    confidence: value == null ? FindingConfidence.unavailable : FindingConfidence.moderate,
  );
}

Finding _headPositionFinding(List<double> headPositions) {
  final value = headPositions.isEmpty ? null : _avg(headPositions);
  return Finding(
    id: 'head_position',
    label: 'Head Position',
    view: 'side',
    value: value,
    unit: 'deg',
    interpretationState:
        value == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: value == null
        ? 'No head-position samples were captured in this recording.'
        : 'Average forward offset of the ear midpoint from the shoulder line, through the '
            'recorded action. A general postural observation, not a bowling-specific validated '
            'metric.',
    formula: 'atan2(|earX − shoulderMidX|, |shoulderMidY − earY|), averaged across all '
        'analysed frames.',
    landmarksUsed: const ['leftEar', 'rightEar', 'leftShoulder', 'rightShoulder'],
    referenceSource: '',
    limitations: 'No cricket-bowling-specific literature was found establishing a validated '
        'normal range for this measurement; reported descriptively only.',
    confidence: value == null ? FindingConfidence.unavailable : FindingConfidence.low,
  );
}

/// Bowling-arm elbow angle — an EXPLORATORY MOTION ESTIMATE ONLY. See the
/// file header: this must never be framed as, or read as, an ICC legality
/// determination.
Finding _elbowFinding(List<double> elbowAngles) {
  final value = elbowAngles.isEmpty ? null : _avg(elbowAngles);
  return Finding(
    id: 'bowling_arm_elbow_angle',
    label: 'Bowling-Arm Elbow Angle (Exploratory Motion Estimate)',
    view: 'side',
    value: value,
    unit: 'deg',
    // Deliberately `unavailable`, not a measured-but-inconclusive state: no
    // interpretation of this number is offered at all, to avoid any
    // appearance of a legality read.
    interpretationState: FindingInterpretation.unavailable,
    interpretationText: value == null
        ? 'No elbow-angle samples were captured in this recording.'
        : 'An exploratory estimate of elbow angle on the more-active arm through the '
            'recorded action, shown for descriptive interest only. This is NOT an ICC '
            'legality determination. The ICC\'s 15-degree elbow-extension law for a '
            'suspect bowling action can only be assessed with calibrated 3D motion '
            'capture in an ICC-accredited biomechanics laboratory — a single 2D '
            'smartphone camera cannot replicate that methodology, and no legal/illegal '
            'classification is made anywhere in this app.',
    formula: '3-point angle at the elbow (shoulder–elbow–wrist) of whichever arm has the '
        'higher (more elevated) wrist in each frame, averaged across all analysed frames.',
    landmarksUsed: const [
      'leftShoulder', 'rightShoulder', 'leftElbow', 'rightElbow', 'leftWrist', 'rightWrist',
    ],
    referenceSource: 'ICC Regulations for the Review of Bowlers Reported for a Suspect Bowling '
        'Action (15-degree elbow-extension threshold) — cited here only to explain why this '
        'app does NOT attempt that determination, not as a basis for this estimate.',
    limitations: 'Single 2D camera, uncalibrated, no synchronised ball-release-frame '
        'detection, no joint-center correction for perspective/limb foreshortening. Not '
        'clinically or legally meaningful — descriptive only.',
    confidence: value == null ? FindingConfidence.unavailable : FindingConfidence.low,
  );
}

Finding _shoulderPelvisSeparationFinding() => const Finding(
      id: 'shoulder_pelvis_separation',
      label: 'Shoulder–Pelvis Separation (Counter-Rotation)',
      view: 'side',
      value: null,
      unit: 'deg',
      interpretationState: FindingInterpretation.unavailable,
      interpretationText: 'Not measurable from this recording.',
      formula: 'Requires independently tracking trunk rotation about the vertical '
          '(longitudinal) axis between the shoulder line and the hip line through the '
          'delivery.',
      landmarksUsed: [],
      referenceSource: 'Crewe H, et al. (2011) — shoulder counter-rotation was strongly '
          'correlated with lumbar rotation range of motion between front-foot contact and '
          'ball release (r=0.63); some reviews report shoulder counter-rotation over 30° as '
          'associated with increased lower-back injury risk, though a causal link is '
          'unconfirmed. Senington B, et al. (2015) measured this with body-worn inertial '
          'sensors, not a single camera.',
      limitations: 'True shoulder-pelvis separation is a rotation about the vertical axis — '
          'foreshortening in a single 2D side-view camera makes this unreliable to estimate '
          'from body landmarks alone; this requires either multiple camera views or '
          'body-worn inertial sensors (as used in the cited studies), neither of which this '
          'capture pipeline currently has.',
      confidence: FindingConfidence.unavailable,
    );

/// Shared "not implemented yet" shape for the delivery-event-timing
/// findings this capture pipeline cannot currently produce (no frame-
/// indexed foot-contact detection, no ball tracking) — honest per PART 6's
/// explicit "Not measurable from this recording" instruction, rather than
/// inventing timing.
Finding _deliveryEventFinding({required String id, required String label}) => Finding(
      id: id,
      label: label,
      view: 'side',
      value: null,
      unit: '',
      interpretationState: FindingInterpretation.unavailable,
      interpretationText: 'Not measurable from this recording — this capture pipeline '
          'does not yet implement frame-indexed foot-contact or ball-release event '
          'detection.',
      formula: '',
      landmarksUsed: const [],
      referenceSource: '',
      limitations: 'Requires per-frame timestamped landmark tracking (for foot-contact '
          'events) and/or ball tracking (for release timing), neither of which is '
          'currently implemented.',
      confidence: FindingConfidence.unavailable,
    );

/// Dynamically picks the elbow angle for whichever arm currently has the
/// higher (more elevated) wrist — kept in sync with the existing arm-arc
/// elevation logic in lib/bowling_analysis_screen.dart's `_extractMetrics`,
/// which already selects "the higher wrist" per frame without hardcoding a
/// bowling-arm side (confirmed correct for both left-arm and right-arm
/// bowlers before this change — not a bug that needed fixing).
double? elbowAngleForFrame({
  required double? lShoulderX, required double? lShoulderY,
  required double? rShoulderX, required double? rShoulderY,
  required double? lElbowX, required double? lElbowY,
  required double? rElbowX, required double? rElbowY,
  required double? lWristX, required double? lWristY,
  required double? rWristX, required double? rWristY,
}) {
  if (lWristY == null || rWristY == null) return null;
  final useLeft = lWristY <= rWristY; // lower y = higher on screen = higher wrist
  final sx = useLeft ? lShoulderX : rShoulderX, sy = useLeft ? lShoulderY : rShoulderY;
  final ex = useLeft ? lElbowX : rElbowX, ey = useLeft ? lElbowY : rElbowY;
  final wx = useLeft ? lWristX : rWristX;
  final wy = useLeft ? lWristY : rWristY; // non-null: both branches promoted by the guard above
  if (sx == null || sy == null || ex == null || ey == null || wx == null) return null;
  return _angle3(sx, sy, ex, ey, wx, wy);
}

double _angle3(double ax, double ay, double bx, double by, double cx, double cy) {
  final v1x = ax - bx, v1y = ay - by;
  final v2x = cx - bx, v2y = cy - by;
  final dot = v1x * v2x + v1y * v2y;
  final m1 = sqrt(v1x * v1x + v1y * v1y);
  final m2 = sqrt(v2x * v2x + v2y * v2y);
  if (m1 == 0 || m2 == 0) return 90;
  return acos((dot / (m1 * m2)).clamp(-1.0, 1.0)) * 180 / pi;
}
