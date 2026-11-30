import 'dart:math';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import '../models/motion_lab_models.dart';

/// The posture Findings catalogue — the terminology/interpretation layer
/// behind the Motion Lab scientific-accuracy upgrade. Each function here
/// computes ONE anatomically-named Finding, fully attributed (formula,
/// landmarks, reference source, limitations, confidence), or returns a
/// Finding with `interpretationState: unavailable` when the required
/// landmarks aren't confidently detected — never a fabricated number.
///
/// These are deliberately SEPARATE from the legacy `_analyzeFrontal`/
/// `_analyzeSagittal` measurement arrays in posture_screen.dart (kept for
/// backward compatibility) — this is the new, citation-backed layer the
/// redesigned results screen actually surfaces.
///
/// IMPORTANT caveat applying to every finding below, repeated in each
/// finding's own `limitations` field rather than just here: these are 2D,
/// single-camera, single-frame screening estimates — not clinical
/// goniometry or radiographic measurement. Reliability of 2D photographic
/// postural assessment is generally good (ICC 0.78–0.99 reported for
/// photograph-vs-radiograph comparison in Dunk et al., "Photographic
/// assessment of sitting posture", BMC Musculoskeletal Disorders 2008,
/// 9:113) but validity against a true clinical/3D gold standard varies by
/// metric and population, and single-camera 2D projection cannot capture
/// true 3D joint angles or account for perspective distortion.
const String _kGeneralLimitation =
    '2D single-camera photo screening estimate, not a clinical goniometric or radiographic '
    'measurement. See Dunk NM et al., BMC Musculoskeletal Disorders 2008;9:113 for photographic '
    'postural-assessment reliability/validity context.';

/// Sent as `algorithmVersion`/`thresholdVersion` on every new save — their
/// presence is what marks a server record as NOT legacy (see
/// MotionLabAssessment.isLegacy in lib/models/motion_lab_models.dart).
const String kPostureAlgorithmVersion = 'posture-v2-2026-11-27';
const String kPostureThresholdVersion = 'posture-thresholds-v1-multi-study';

double _angleFromHorizontalDeg(PoseLandmark a, PoseLandmark b) {
  final dx = (b.x - a.x).abs();
  final dy = (b.y - a.y).abs();
  return atan2(dy, dx) * 180 / pi;
}

double _round1(double v) => (v * 10).round() / 10;

FindingConfidence _confidenceFor(List<double> likelihoods) {
  if (likelihoods.isEmpty) return FindingConfidence.unavailable;
  final minL = likelihoods.reduce(min);
  if (minL >= 0.8) return FindingConfidence.high;
  if (minL >= 0.6) return FindingConfidence.moderate;
  return FindingConfidence.low;
}

Finding _unavailable({required String id, required String label, required String view, required String why}) {
  return Finding(
    id: id, label: label, view: view, value: null, unit: '',
    interpretationState: FindingInterpretation.unavailable,
    interpretationText: why,
    formula: '', landmarksUsed: const [], referenceSource: '',
    limitations: _kGeneralLimitation, confidence: FindingConfidence.unavailable,
  );
}

// ── FRONTAL ──────────────────────────────────────────────────────────────

List<Finding> computeFrontalFindings(Pose pose) {
  final findings = <Finding>[];
  final lShoulder = pose.landmarks[PoseLandmarkType.leftShoulder];
  final rShoulder = pose.landmarks[PoseLandmarkType.rightShoulder];
  final lHip = pose.landmarks[PoseLandmarkType.leftHip];
  final rHip = pose.landmarks[PoseLandmarkType.rightHip];
  final nose = pose.landmarks[PoseLandmarkType.nose];
  final lKnee = pose.landmarks[PoseLandmarkType.leftKnee];
  final rKnee = pose.landmarks[PoseLandmarkType.rightKnee];
  final lAnkle = pose.landmarks[PoseLandmarkType.leftAnkle];
  final rAnkle = pose.landmarks[PoseLandmarkType.rightAnkle];

  if (lShoulder == null || rShoulder == null || lHip == null || rHip == null) {
    return [_unavailable(
      id: 'frontal_general', label: 'Frontal Posture Screen', view: 'frontal',
      why: 'Shoulders/hips not confidently detected — this capture should have been rejected by the capture-quality gate.',
    )];
  }

  final shoulderMidX = (lShoulder.x + rShoulder.x) / 2;
  final shoulderMidY = (lShoulder.y + rShoulder.y) / 2;
  final hipMidX = (lHip.x + rHip.x) / 2;
  final hipMidY = (lHip.y + rHip.y) / 2;
  final torsoH = (hipMidY - shoulderMidY).abs();

  // 1. Head Lateral Tilt — head midline offset from shoulder midline,
  // expressed as an angle from vertical. No single published clinical
  // cutoff exists for this exact 2D photographic measure, so this is
  // reported as a screening band, not a diagnostic threshold.
  if (nose != null && torsoH > 0) {
    final headOffset = (nose.x - shoulderMidX).abs();
    final angleDeg = _round1(atan2(headOffset, torsoH) * 180 / pi);
    final state = angleDeg < 8
        ? FindingInterpretation.withinReference
        : angleDeg < 18
            ? FindingInterpretation.possibleDeviation
            : FindingInterpretation.reviewSuggested;
    findings.add(Finding(
      id: 'head_lateral_tilt', label: 'Head Lateral Tilt', view: 'frontal',
      value: angleDeg, unit: 'deg', interpretationState: state,
      interpretationText: state == FindingInterpretation.withinReference
          ? 'Head midline is close to the shoulder midline.'
          : 'Head midline is offset from the shoulder midline — may reflect head tilt, lean, or camera angle.',
      formula: 'atan2(|nose.x − shoulderMidpoint.x|, |shoulderMidpoint.y − hipMidpoint.y|)',
      landmarksUsed: const ['nose', 'leftShoulder', 'rightShoulder'],
      referenceSource: 'No single published clinical cutoff for this 2D photographic measure; '
          'screening band only, not a diagnostic threshold.',
      limitations: _kGeneralLimitation, confidence: _confidenceFor([nose.likelihood, lShoulder.likelihood, rShoulder.likelihood]),
    ));
  } else {
    findings.add(_unavailable(id: 'head_lateral_tilt', label: 'Head Lateral Tilt', view: 'frontal', why: 'Nose landmark not detected.'));
  }

  // 2. Shoulder Height Asymmetry
  {
    final angleDeg = _round1(_angleFromHorizontalDeg(lShoulder, rShoulder));
    final state = angleDeg < 3
        ? FindingInterpretation.withinReference
        : angleDeg < 8
            ? FindingInterpretation.possibleDeviation
            : FindingInterpretation.reviewSuggested;
    findings.add(Finding(
      id: 'shoulder_height_asymmetry', label: 'Shoulder Height Asymmetry', view: 'frontal',
      value: angleDeg, unit: 'deg', interpretationState: state,
      interpretationText: state == FindingInterpretation.withinReference
          ? 'Shoulders are close to level.'
          : 'A measurable height difference between shoulders was detected.',
      formula: 'angle of the left-shoulder-to-right-shoulder line from horizontal',
      landmarksUsed: const ['leftShoulder', 'rightShoulder'],
      referenceSource: 'No universally agreed photographic cutoff identified; band set conservatively '
          'relative to measurement noise in 2D landmark detection, not a published diagnostic value.',
      limitations: _kGeneralLimitation, confidence: _confidenceFor([lShoulder.likelihood, rShoulder.likelihood]),
    ));
  }

  // 3. Frontal-Plane Trunk Asymmetry — NOT a scoliosis screen (2D body
  // asymmetry cannot diagnose scoliosis; renamed and de-medicalized from
  // the legacy "Scoliosis Screen" label per this upgrade's explicit
  // requirement not to imply a spinal diagnosis from photographic lean).
  {
    final angleDeg = _round1(atan2((shoulderMidX - hipMidX).abs(), torsoH) * 180 / pi);
    final state = angleDeg < 4
        ? FindingInterpretation.withinReference
        : angleDeg < 10
            ? FindingInterpretation.possibleDeviation
            : FindingInterpretation.reviewSuggested;
    findings.add(Finding(
      id: 'frontal_trunk_asymmetry', label: 'Frontal-Plane Trunk Asymmetry', view: 'frontal',
      value: angleDeg, unit: 'deg', interpretationState: state,
      interpretationText: state == FindingInterpretation.withinReference
          ? 'Shoulder midpoint is close to vertically aligned over the hip midpoint.'
          : 'Lateral offset detected between shoulder and hip midpoints — a visual asymmetry screen only; '
            'this cannot diagnose scoliosis or any structural spinal condition from a single photograph.',
      formula: 'atan2(|shoulderMidpoint.x − hipMidpoint.x|, torso height)',
      landmarksUsed: const ['leftShoulder', 'rightShoulder', 'leftHip', 'rightHip'],
      referenceSource: 'Screening heuristic only — 2D frontal-plane lateral lean cannot differentiate '
          'postural asymmetry from structural spinal deviation; no diagnostic claim is made.',
      limitations: '$_kGeneralLimitation Never a scoliosis diagnosis — only a clinical exam/radiograph can establish that.',
      confidence: _confidenceFor([lShoulder.likelihood, rShoulder.likelihood, lHip.likelihood, rHip.likelihood]),
    ));
  }

  // 4. Pelvic Obliquity
  {
    final angleDeg = _round1(_angleFromHorizontalDeg(lHip, rHip));
    final state = angleDeg < 3
        ? FindingInterpretation.withinReference
        : angleDeg < 7
            ? FindingInterpretation.possibleDeviation
            : FindingInterpretation.reviewSuggested;
    findings.add(Finding(
      id: 'pelvic_obliquity', label: 'Pelvic Obliquity', view: 'frontal',
      value: angleDeg, unit: 'deg', interpretationState: state,
      interpretationText: state == FindingInterpretation.withinReference
          ? 'Hips are close to level.'
          : 'A measurable height difference between hips was detected — possible leg-length or '
            'muscular asymmetry; clinical correlation needed.',
      formula: 'angle of the left-hip-to-right-hip line from horizontal',
      landmarksUsed: const ['leftHip', 'rightHip'],
      referenceSource: 'No credible published photographic cutoff identified for this exact measure; '
          'screening band only.',
      limitations: _kGeneralLimitation, confidence: _confidenceFor([lHip.likelihood, rHip.likelihood]),
    ));
  }

  // 5. Frontal-Plane Knee Alignment — NOT equivalent to clinical Q-angle
  // (which is measured ASIS–patella–tibial-tuberosity and typically cited
  // as ~10-14° in males, ~15-17° in females in orthopedic literature). This
  // 2D hip-knee-ankle angle is a different, cruder geometric proxy, so no
  // Q-angle normative number is applied to it — labelled and caveated
  // accordingly rather than claiming Genu Valgum/Varum as if diagnostic.
  if (lKnee != null && rKnee != null && lAnkle != null && rAnkle != null) {
    double kneeAngle(PoseLandmark hip, PoseLandmark knee, PoseLandmark ankle) {
      final v1x = hip.x - knee.x, v1y = hip.y - knee.y;
      final v2x = ankle.x - knee.x, v2y = ankle.y - knee.y;
      final dot = v1x * v2x + v1y * v2y;
      final m1 = sqrt(v1x * v1x + v1y * v1y), m2 = sqrt(v2x * v2x + v2y * v2y);
      if (m1 == 0 || m2 == 0) return 180;
      return acos((dot / (m1 * m2)).clamp(-1.0, 1.0)) * 180 / pi;
    }
    final lDeviation = (180 - kneeAngle(lHip, lKnee, lAnkle)).abs();
    final rDeviation = (180 - kneeAngle(rHip, rKnee, rAnkle)).abs();
    final avgDeviation = _round1((lDeviation + rDeviation) / 2);
    final state = avgDeviation < 6
        ? FindingInterpretation.withinReference
        : avgDeviation < 14
            ? FindingInterpretation.possibleDeviation
            : FindingInterpretation.reviewSuggested;
    findings.add(Finding(
      id: 'frontal_knee_alignment', label: 'Frontal-Plane Knee Alignment', view: 'frontal',
      value: avgDeviation, unit: 'deg', interpretationState: state,
      interpretationText: state == FindingInterpretation.withinReference
          ? 'Hip-knee-ankle line is close to straight in the frontal plane.'
          : 'Hip-knee-ankle line deviates from straight — possible inward (valgus) or outward (varus) '
            'knee alignment pattern. This is NOT the clinically-measured Q-angle.',
      formula: 'deviation from 180° of the hip-knee-ankle angle, averaged across both legs',
      landmarksUsed: const ['leftHip', 'rightHip', 'leftKnee', 'rightKnee', 'leftAnkle', 'rightAnkle'],
      referenceSource: 'Not equivalent to clinical Q-angle (ASIS-patella-tibial tuberosity, '
          'commonly cited ~10-14° males / ~15-17° females in orthopedic literature) — that angle requires '
          'landmarks (ASIS, patella centre) this pose model does not provide, so no Q-angle norm is applied here.',
      limitations: '$_kGeneralLimitation Do not interpret as genu valgum/varum diagnosis.',
      confidence: _confidenceFor([lKnee.likelihood, rKnee.likelihood, lAnkle.likelihood, rAnkle.likelihood]),
    ));
  } else {
    findings.add(_unavailable(id: 'frontal_knee_alignment', label: 'Frontal-Plane Knee Alignment', view: 'frontal', why: 'Knee/ankle landmarks not detected.'));
  }

  // 6. Foot Progression — only when geometry genuinely permits; a typical
  // smartphone frontal shot rarely gives a reliable foot-angle read, so this
  // is marked low-confidence/unavailable far more often than the other
  // findings, honestly reflecting that limitation rather than guessing.
  findings.add(_unavailable(
    id: 'foot_progression', label: 'Foot Progression / In-Toeing / Out-Toeing', view: 'frontal',
    why: 'Reliable foot-progression angle requires a top-down or floor-level view; a standing frontal '
        'photo does not provide the geometry needed for a trustworthy estimate.',
  ));

  return findings;
}

// ── SAGITTAL ─────────────────────────────────────────────────────────────

List<Finding> computeSagittalFindings(Pose pose) {
  final findings = <Finding>[];
  final lShoulder = pose.landmarks[PoseLandmarkType.leftShoulder];
  final rShoulder = pose.landmarks[PoseLandmarkType.rightShoulder];
  final lHip = pose.landmarks[PoseLandmarkType.leftHip];
  final rHip = pose.landmarks[PoseLandmarkType.rightHip];
  final lKnee = pose.landmarks[PoseLandmarkType.leftKnee];
  final rKnee = pose.landmarks[PoseLandmarkType.rightKnee];
  final lAnkle = pose.landmarks[PoseLandmarkType.leftAnkle];
  final rAnkle = pose.landmarks[PoseLandmarkType.rightAnkle];
  final lEar = pose.landmarks[PoseLandmarkType.leftEar];
  final rEar = pose.landmarks[PoseLandmarkType.rightEar];

  final leftScore = (lShoulder?.likelihood ?? 0) + (lHip?.likelihood ?? 0) + (lKnee?.likelihood ?? 0) + (lAnkle?.likelihood ?? 0);
  final rightScore = (rShoulder?.likelihood ?? 0) + (rHip?.likelihood ?? 0) + (rKnee?.likelihood ?? 0) + (rAnkle?.likelihood ?? 0);
  final useLeft = leftScore >= rightScore;
  final shoulder = useLeft ? lShoulder : rShoulder;
  final hip = useLeft ? lHip : rHip;
  final knee = useLeft ? lKnee : rKnee;
  final ankle = useLeft ? lAnkle : rAnkle;
  final ear = useLeft ? lEar : rEar;

  if (shoulder == null || hip == null) {
    return [_unavailable(id: 'sagittal_general', label: 'Sagittal Posture Screen', view: 'sagittal', why: 'Shoulder/hip not confidently detected.')];
  }
  final torsoH = (hip.y - shoulder.y).abs();

  // 1. Craniovertebral Angle (CVA) / Forward Head Posture — real,
  // citation-backed threshold band, with the lack-of-consensus explicitly
  // stated (per literature review: cutoffs reported 44-55° across studies).
  if (ear != null && torsoH > 0) {
    // CVA proper is measured as the angle between a horizontal line through
    // C7 and the line from C7 to the tragus; we don't have a C7 landmark,
    // so this uses shoulder as the C7 proxy (a known, documented proxy
    // substitution used when only shoulder/ear landmarks are available).
    final dx = (ear.x - shoulder.x).abs();
    final dy = (ear.y - shoulder.y).abs();
    final cva = _round1(atan2(dy, dx) * 180 / pi);
    final state = cva >= 50
        ? FindingInterpretation.withinReference
        : cva >= 44
            ? FindingInterpretation.reviewSuggested // literature disagrees in this band — be honest
            : FindingInterpretation.possibleDeviation;
    findings.add(Finding(
      id: 'craniovertebral_angle', label: 'Craniovertebral Angle (CVA) / Forward Head Posture', view: 'sagittal',
      value: cva, unit: 'deg', interpretationState: state,
      interpretationText: switch (state) {
        FindingInterpretation.withinReference => 'CVA is above the commonly-cited normal range (≥50°).',
        FindingInterpretation.reviewSuggested => 'CVA falls in a band where published cutoffs disagree (44-50°) — borderline, review suggested.',
        _ => 'CVA is below the commonly-cited forward-head-posture threshold (<44°).',
      },
      formula: 'angle between the ear-to-shoulder line and the horizontal (shoulder used as a C7 proxy — '
          'no C7 landmark is available from this pose model)',
      landmarksUsed: [useLeft ? 'leftEar' : 'rightEar', useLeft ? 'leftShoulder' : 'rightShoulder'],
      referenceSource: 'No single consensus cutoff exists in the literature; reported cutoffs for CVA '
          'forward-head-posture range approximately 44-55° across studies (see review discussion, '
          'PMC11042887). This screen uses a conservative multi-study band, not one paper\'s single value.',
      limitations: '$_kGeneralLimitation Uses shoulder as a C7 proxy (true CVA is measured from C7), which '
          'shifts absolute values versus clinical goniometry — treat the banding, not the raw degree value, '
          'as the meaningful output.',
      confidence: _confidenceFor([ear.likelihood, shoulder.likelihood]),
    ));
  } else {
    findings.add(_unavailable(id: 'craniovertebral_angle', label: 'Craniovertebral Angle (CVA) / Forward Head Posture', view: 'sagittal', why: 'Ear landmark not detected.'));
  }

  // 2. Sagittal Shoulder Alignment (renamed from "Neck Angle" — what it
  // actually measures is ear-shoulder-hip angle, a shoulder/upper-trunk
  // alignment proxy, not a true cervical/neck angle).
  if (ear != null) {
    final v1x = ear.x - shoulder.x, v1y = ear.y - shoulder.y;
    final v2x = hip.x - shoulder.x, v2y = hip.y - shoulder.y;
    final dot = v1x * v2x + v1y * v2y;
    final m1 = sqrt(v1x * v1x + v1y * v1y), m2 = sqrt(v2x * v2x + v2y * v2y);
    final angle = (m1 == 0 || m2 == 0) ? 180.0 : acos((dot / (m1 * m2)).clamp(-1.0, 1.0)) * 180 / pi;
    final dev = _round1((180 - angle).abs());
    final state = dev < 15
        ? FindingInterpretation.withinReference
        : dev < 30
            ? FindingInterpretation.possibleDeviation
            : FindingInterpretation.reviewSuggested;
    findings.add(Finding(
      id: 'sagittal_shoulder_alignment', label: 'Sagittal Shoulder Alignment', view: 'sagittal',
      value: dev, unit: 'deg', interpretationState: state,
      interpretationText: state == FindingInterpretation.withinReference
          ? 'Ear-shoulder-hip alignment is close to the expected straight line.'
          : 'Ear-shoulder-hip alignment deviates from straight — may reflect rounded shoulders or '
            'upper-trunk lean; this is an alignment proxy, not a cervical spine angle measurement.',
      formula: '180° minus the angle at the shoulder vertex between ear and hip',
      landmarksUsed: [useLeft ? 'leftEar' : 'rightEar', useLeft ? 'leftShoulder' : 'rightShoulder', useLeft ? 'leftHip' : 'rightHip'],
      referenceSource: 'No published clinical cutoff identified for this specific 2D proxy angle; screening band only.',
      limitations: _kGeneralLimitation, confidence: _confidenceFor([ear.likelihood, shoulder.likelihood, hip.likelihood]),
    ));
  } else {
    findings.add(_unavailable(id: 'sagittal_shoulder_alignment', label: 'Sagittal Shoulder Alignment', view: 'sagittal', why: 'Ear landmark not detected.'));
  }

  // 3. Trunk Inclination — NOT quantified as a clinical thoracic-kyphosis
  // angle (legacy code called this "Thoracic (Kyphosis)" — removed per
  // this upgrade's explicit instruction not to claim a clinical spinal
  // curvature angle this method can't reliably measure: true kyphosis is a
  // curvature along the spine, not a 2-point shoulder-hip lean).
  if (torsoH > 0) {
    final trunkOffset = (shoulder.x - hip.x).abs();
    final angleDeg = _round1(atan2(trunkOffset, torsoH) * 180 / pi);
    final state = angleDeg < 8
        ? FindingInterpretation.withinReference
        : angleDeg < 18
            ? FindingInterpretation.possibleDeviation
            : FindingInterpretation.reviewSuggested;
    findings.add(Finding(
      id: 'trunk_inclination', label: 'Trunk Inclination', view: 'sagittal',
      value: angleDeg, unit: 'deg', interpretationState: state,
      interpretationText: state == FindingInterpretation.withinReference
          ? 'Trunk is close to upright over the hip.'
          : 'Forward or backward trunk lean detected relative to the hip. This is a whole-trunk lean '
            'measure, not a thoracic kyphosis (spinal curvature) angle — a 2-point shoulder-hip line '
            'cannot capture curvature along the spine.',
      formula: 'atan2(|shoulder.x − hip.x|, torso height)',
      landmarksUsed: [useLeft ? 'leftShoulder' : 'rightShoulder', useLeft ? 'leftHip' : 'rightHip'],
      referenceSource: 'Screening heuristic; not a substitute for a thoracic kyphosis angle, which '
          'requires multiple spinal landmarks this pose model does not provide.',
      limitations: '$_kGeneralLimitation Never report as a kyphosis/lordosis angle.',
      confidence: _confidenceFor([shoulder.likelihood, hip.likelihood]),
    ));
  }

  // 4. Sagittal Pelvis Alignment (renamed from "Swayback / Hip Plumb").
  if (ankle != null) {
    final legH = (ankle.y - hip.y).abs();
    if (legH > 0) {
      final hipAnkleOffset = (hip.x - ankle.x).abs();
      final angleDeg = _round1(atan2(hipAnkleOffset, legH) * 180 / pi);
      final state = angleDeg < 6
          ? FindingInterpretation.withinReference
          : angleDeg < 15
              ? FindingInterpretation.possibleDeviation
              : FindingInterpretation.reviewSuggested;
      findings.add(Finding(
        id: 'sagittal_pelvis_alignment', label: 'Sagittal Pelvis Alignment', view: 'sagittal',
        value: angleDeg, unit: 'deg', interpretationState: state,
        interpretationText: state == FindingInterpretation.withinReference
            ? 'Hip is close to plumb over the ankle.'
            : 'Hip is displaced forward/backward of the ankle — possible anterior pelvic shift ("swayback") pattern.',
        formula: 'atan2(|hip.x − ankle.x|, leg height)',
        landmarksUsed: [useLeft ? 'leftHip' : 'rightHip', useLeft ? 'leftAnkle' : 'rightAnkle'],
        referenceSource: 'No published clinical cutoff identified for this specific 2D plumb-line proxy; screening band only.',
        limitations: _kGeneralLimitation, confidence: _confidenceFor([hip.likelihood, ankle.likelihood]),
      ));
    }
  } else {
    findings.add(_unavailable(id: 'sagittal_pelvis_alignment', label: 'Sagittal Pelvis Alignment', view: 'sagittal', why: 'Ankle landmark not detected.'));
  }

  // 5. Knee Flexion / Possible Genu Recurvatum
  if (knee != null && ankle != null) {
    final legH = (ankle.y - hip.y).abs();
    if (legH > 0) {
      final t = (hip.y - knee.y) / (hip.y - ankle.y);
      final expectedKX = hip.x + t * (ankle.x - hip.x);
      final deviation = (knee.x - expectedKX).abs();
      final angleDeg = _round1(atan2(deviation, legH) * 180 / pi);
      final state = angleDeg < 5
          ? FindingInterpretation.withinReference
          : angleDeg < 12
              ? FindingInterpretation.possibleDeviation
              : FindingInterpretation.reviewSuggested;
      findings.add(Finding(
        id: 'knee_flexion_recurvatum', label: 'Knee Flexion / Possible Genu Recurvatum', view: 'sagittal',
        value: angleDeg, unit: 'deg', interpretationState: state,
        interpretationText: state == FindingInterpretation.withinReference
            ? 'Knee is close to the expected hip-ankle line.'
            : 'Knee deviates from the expected hip-ankle line — possible hyperextension (genu recurvatum) '
              'pattern; screening flag only, not a diagnosis.',
        formula: 'knee\'s horizontal deviation from the straight hip-to-ankle line, as an angle',
        landmarksUsed: [useLeft ? 'leftHip' : 'rightHip', useLeft ? 'leftKnee' : 'rightKnee', useLeft ? 'leftAnkle' : 'rightAnkle'],
        referenceSource: 'No published clinical cutoff identified for this specific 2D proxy; screening band only.',
        limitations: _kGeneralLimitation, confidence: _confidenceFor([hip.likelihood, knee.likelihood, ankle.likelihood]),
      ));
    }
  } else {
    findings.add(_unavailable(id: 'knee_flexion_recurvatum', label: 'Knee Flexion / Possible Genu Recurvatum', view: 'sagittal', why: 'Knee/ankle landmarks not detected.'));
  }

  // 6. Arch height — explicitly marked unavailable per this upgrade's
  // instruction to remove/qualify unsupported arch-height estimates from
  // an unsuitable camera view (a standing side-profile photo, typically
  // shod, cannot reliably measure medial longitudinal arch height).
  findings.add(_unavailable(
    id: 'foot_arch_height', label: 'Foot Arch Height', view: 'sagittal',
    why: 'A standing side-profile photo (often with footwear) does not provide reliable geometry for '
        'arch-height / pes planus / pes cavus screening — removed as unsupported from this camera view.',
  ));

  return findings;
}
