import 'dart:math';
import 'dart:ui';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

/// Capture-acceptance gate for Posture — runs BEFORE any measurement is
/// computed. A person being present in frame (poses.isNotEmpty) is not
/// enough: the same ML Kit detector will still return (low-confidence,
/// extrapolated) landmark positions for body parts that are nowhere in the
/// photo — e.g. a close-up face shot still returns a "knee" and "ankle"
/// landmark, just wildly unreliable ones — so without this gate those
/// extrapolated points were silently fed into the angle math as if real,
/// producing fabricated full-body measurements from a face close-up. This
/// is the fix for that root cause.
///
/// Every threshold below is a named, documented constant — deliberately not
/// one blanket confidence score, since "is this a full-body standing shot",
/// "is the person really facing the camera", and "is any given joint
/// trustworthy" are different questions that need different signals.
class PostureCaptureValidation {
  static const double kMinLandmarkLikelihood = 0.55;

  /// Minimum fraction of the image's vertical extent the detected body must
  /// span (shoulder-midpoint to ankle-midpoint) to count as a full-body
  /// standing shot rather than a close-up crop (face, torso-only, etc).
  static const double kMinBodySpanRatio = 0.38;

  /// Frontal orientation check: shoulder-width must be a meaningful fraction
  /// of torso height. A true side-on (sagittal) photo collapses shoulder
  /// width toward zero in 2D projection — this catches a sagittal photo
  /// mistakenly submitted as frontal.
  static const double kMinFrontalShoulderWidthRatio = 0.14;

  /// Sagittal orientation check: the inverse — shoulder width must stay
  /// small relative to torso height for a genuine side profile. Catches a
  /// frontal photo mistakenly submitted as sagittal.
  static const double kMaxSagittalShoulderWidthRatio = 0.30;

  /// Max tolerated tilt (degrees from vertical) of the hip-to-shoulder
  /// midline before a capture is rejected as too tilted/angled to measure
  /// reliably (extreme camera roll or a non-standing subject).
  static const double kMaxBodyTiltDegrees = 35.0;
}

/// One view's capture-acceptance outcome. [accepted] gates whether any
/// Finding is computed for this view — a rejected capture never reaches the
/// measurement stage, matching the "no person detected" blocking pattern
/// already used elsewhere in Motion Lab (never a fabricated stand-in for a
/// view that failed its quality check).
class CaptureQualityResult {
  final bool accepted;
  final String? rejectionReason;
  final String view; // 'frontal' | 'sagittal'
  final Map<String, double> landmarkLikelihood;

  const CaptureQualityResult({
    required this.accepted,
    required this.rejectionReason,
    required this.view,
    required this.landmarkLikelihood,
  });

  Map<String, dynamic> toJson() => {
        'accepted': accepted,
        if (rejectionReason != null) 'rejectionReason': rejectionReason,
        'view': view,
        'landmarkLikelihood': landmarkLikelihood,
      };
}

double? _likelihood(Pose pose, PoseLandmarkType t) => pose.landmarks[t]?.likelihood;

bool _above(Pose pose, PoseLandmarkType t, double min) {
  final l = _likelihood(pose, t);
  return l != null && l >= min;
}

/// Validates a frontal-view capture. [imageSize] is the decoded photo's
/// pixel dimensions (landmark coordinates are in that same space).
CaptureQualityResult validateFrontalCapture(Pose pose, Size imageSize) {
  const req = [
    PoseLandmarkType.leftShoulder, PoseLandmarkType.rightShoulder,
    PoseLandmarkType.leftHip, PoseLandmarkType.rightHip,
    PoseLandmarkType.leftKnee, PoseLandmarkType.rightKnee,
    PoseLandmarkType.leftAnkle, PoseLandmarkType.rightAnkle,
  ];
  final likelihoods = <String, double>{
    for (final t in req) t.name: _likelihood(pose, t) ?? 0.0,
  };

  for (final t in req) {
    if (!_above(pose, t, PostureCaptureValidation.kMinLandmarkLikelihood)) {
      return CaptureQualityResult(
        accepted: false,
        rejectionReason:
            'Full body not clearly visible (${t.name} not confidently detected). '
            'Step back so your shoulders, hips, knees and ankles are all in frame.',
        view: 'frontal',
        landmarkLikelihood: likelihoods,
      );
    }
  }

  final lShoulder = pose.landmarks[PoseLandmarkType.leftShoulder]!;
  final rShoulder = pose.landmarks[PoseLandmarkType.rightShoulder]!;
  final lHip = pose.landmarks[PoseLandmarkType.leftHip]!;
  final rHip = pose.landmarks[PoseLandmarkType.rightHip]!;
  final lAnkle = pose.landmarks[PoseLandmarkType.leftAnkle]!;
  final rAnkle = pose.landmarks[PoseLandmarkType.rightAnkle]!;

  final shoulderMidY = (lShoulder.y + rShoulder.y) / 2;
  final ankleMidY = (lAnkle.y + rAnkle.y) / 2;
  final bodySpan = (ankleMidY - shoulderMidY).abs();
  if (imageSize.height > 0 && bodySpan / imageSize.height < PostureCaptureValidation.kMinBodySpanRatio) {
    return CaptureQualityResult(
      accepted: false,
      rejectionReason: 'This looks like a close-up, not a full-body standing photo. '
          'Step back until your head and feet are both visible in frame.',
      view: 'frontal',
      landmarkLikelihood: likelihoods,
    );
  }

  final torsoH = (((lHip.y + rHip.y) / 2) - shoulderMidY).abs();
  final shoulderWidth = (lShoulder.x - rShoulder.x).abs();
  if (torsoH > 0 && shoulderWidth / torsoH < PostureCaptureValidation.kMinFrontalShoulderWidthRatio) {
    return CaptureQualityResult(
      accepted: false,
      rejectionReason: 'This looks like a side-on photo, not a front-facing one. '
          'Face the camera directly for the frontal view.',
      view: 'frontal',
      landmarkLikelihood: likelihoods,
    );
  }

  final hipMidX = (lHip.x + rHip.x) / 2;
  final hipMidY = (lHip.y + rHip.y) / 2;
  final shoulderMidX = (lShoulder.x + rShoulder.x) / 2;
  final tiltDx = (shoulderMidX - hipMidX).abs();
  final tiltDy = (shoulderMidY - hipMidY).abs();
  final tiltDeg = tiltDy > 0 ? (atan2(tiltDx, tiltDy) * 180 / pi) : 90.0;
  if (tiltDeg > PostureCaptureValidation.kMaxBodyTiltDegrees) {
    return CaptureQualityResult(
      accepted: false,
      rejectionReason: 'The camera or your stance looks too tilted to measure reliably. '
          'Stand upright with the camera level, then retake.',
      view: 'frontal',
      landmarkLikelihood: likelihoods,
    );
  }

  return CaptureQualityResult(accepted: true, rejectionReason: null, view: 'frontal', landmarkLikelihood: likelihoods);
}

/// Validates a sagittal (side-profile) capture, using whichever side has
/// better-detected landmarks — mirrors the existing left/right selection
/// already used by the sagittal analysis in posture_screen.dart.
CaptureQualityResult validateSagittalCapture(Pose pose, Size imageSize) {
  double score(List<PoseLandmarkType> ts) =>
      ts.fold(0.0, (sum, t) => sum + (_likelihood(pose, t) ?? 0));
  const leftSide = [
    PoseLandmarkType.leftShoulder, PoseLandmarkType.leftHip,
    PoseLandmarkType.leftKnee, PoseLandmarkType.leftAnkle,
  ];
  const rightSide = [
    PoseLandmarkType.rightShoulder, PoseLandmarkType.rightHip,
    PoseLandmarkType.rightKnee, PoseLandmarkType.rightAnkle,
  ];
  final useLeft = score(leftSide) >= score(rightSide);
  final side = useLeft ? leftSide : rightSide;
  final ear = useLeft ? PoseLandmarkType.leftEar : PoseLandmarkType.rightEar;

  final likelihoods = <String, double>{
    for (final t in [...side, ear]) t.name: _likelihood(pose, t) ?? 0.0,
  };

  for (final t in side) {
    if (!_above(pose, t, PostureCaptureValidation.kMinLandmarkLikelihood)) {
      return CaptureQualityResult(
        accepted: false,
        rejectionReason:
            'Key side-on landmarks not confidently detected. Stand fully side-on with your '
            'shoulder, hip, knee and ankle all visible, well-lit, in frame.',
        view: 'sagittal',
        landmarkLikelihood: likelihoods,
      );
    }
  }
  if (!_above(pose, ear, PostureCaptureValidation.kMinLandmarkLikelihood)) {
    return CaptureQualityResult(
      accepted: false,
      rejectionReason: 'Your ear/head isn\'t clearly visible in profile — needed for the '
          'forward-head-posture measurement. Retake with your head and neck unobstructed.',
      view: 'sagittal',
      landmarkLikelihood: likelihoods,
    );
  }

  final shoulder = pose.landmarks[useLeft ? PoseLandmarkType.leftShoulder : PoseLandmarkType.rightShoulder]!;
  final hip = pose.landmarks[useLeft ? PoseLandmarkType.leftHip : PoseLandmarkType.rightHip]!;
  final otherShoulder = pose.landmarks[useLeft ? PoseLandmarkType.rightShoulder : PoseLandmarkType.leftShoulder];
  final ankle = pose.landmarks[useLeft ? PoseLandmarkType.leftAnkle : PoseLandmarkType.rightAnkle]!;

  final torsoH = (hip.y - shoulder.y).abs();
  final bodySpan = (ankle.y - shoulder.y).abs();
  if (imageSize.height > 0 && bodySpan / imageSize.height < PostureCaptureValidation.kMinBodySpanRatio) {
    return CaptureQualityResult(
      accepted: false,
      rejectionReason: 'This looks like a close-up, not a full-body standing photo. '
          'Step back until your head and feet are both visible in frame.',
      view: 'sagittal',
      landmarkLikelihood: likelihoods,
    );
  }

  // Orientation sanity: in a true side profile the two shoulders nearly
  // overlap in x (one occludes the other); a frontal photo spreads them
  // out. Only checked when ML Kit also reports the far shoulder.
  if (otherShoulder != null && torsoH > 0) {
    final shoulderSeparation = (shoulder.x - otherShoulder.x).abs();
    if (shoulderSeparation / torsoH > PostureCaptureValidation.kMaxSagittalShoulderWidthRatio) {
      return CaptureQualityResult(
        accepted: false,
        rejectionReason: 'This looks like a front-facing photo, not a side profile. '
            'Turn fully sideways to the camera for the sagittal view.',
        view: 'sagittal',
        landmarkLikelihood: likelihoods,
      );
    }
  }

  return CaptureQualityResult(accepted: true, rejectionReason: null, view: 'sagittal', landmarkLikelihood: likelihoods);
}
