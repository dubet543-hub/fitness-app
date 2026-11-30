import 'package:flutter/material.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import '../core/theme.dart';

/// Draws the detected body as a joint-to-joint skeleton (lines + dots) over
/// a camera frame or captured photo — shared by Posture, Bowling, and
/// Running so all three Bio Lab tools render the same overlay.
///
/// [imageWidth]/[imageHeight] is the coordinate space the landmarks were
/// detected in (the source frame or decoded photo); the painter scales them
/// to whatever [Size] it's asked to paint into.
class PoseSkeletonPainter extends CustomPainter {
  final List<Pose> poses;
  final double imageWidth;
  final double imageHeight;

  PoseSkeletonPainter({
    required this.poses,
    required this.imageWidth,
    required this.imageHeight,
  });

  // Anatomically-adjacent landmark pairs to connect. Kept to the limbs,
  // trunk, and a simple neck/face indicator — not a medical-grade rig.
  static const _bones = <(PoseLandmarkType, PoseLandmarkType)>[
    // Arms
    (PoseLandmarkType.leftShoulder, PoseLandmarkType.leftElbow),
    (PoseLandmarkType.leftElbow, PoseLandmarkType.leftWrist),
    (PoseLandmarkType.rightShoulder, PoseLandmarkType.rightElbow),
    (PoseLandmarkType.rightElbow, PoseLandmarkType.rightWrist),
    // Trunk
    (PoseLandmarkType.leftShoulder, PoseLandmarkType.rightShoulder),
    (PoseLandmarkType.leftHip, PoseLandmarkType.rightHip),
    (PoseLandmarkType.leftShoulder, PoseLandmarkType.leftHip),
    (PoseLandmarkType.rightShoulder, PoseLandmarkType.rightHip),
    // Legs
    (PoseLandmarkType.leftHip, PoseLandmarkType.leftKnee),
    (PoseLandmarkType.leftKnee, PoseLandmarkType.leftAnkle),
    (PoseLandmarkType.rightHip, PoseLandmarkType.rightKnee),
    (PoseLandmarkType.rightKnee, PoseLandmarkType.rightAnkle),
    // Neck / face indicator
    (PoseLandmarkType.leftShoulder, PoseLandmarkType.leftEar),
    (PoseLandmarkType.rightShoulder, PoseLandmarkType.rightEar),
  ];

  static const _minLikelihood = 0.5;

  @override
  void paint(Canvas canvas, Size size) {
    if (poses.isEmpty || imageWidth <= 0 || imageHeight <= 0) return;
    final pose = poses.first;

    Offset? pt(PoseLandmarkType t) {
      final lm = pose.landmarks[t];
      if (lm == null || lm.likelihood < _minLikelihood) return null;
      return Offset(
        lm.x * size.width / imageWidth,
        lm.y * size.height / imageHeight,
      );
    }

    final bonePaint = Paint()
      ..color = kAccent
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final jointPaint = Paint()
      ..color = kAccent
      ..style = PaintingStyle.fill;

    for (final (a, b) in _bones) {
      final pa = pt(a);
      final pb = pt(b);
      if (pa != null && pb != null) {
        canvas.drawLine(pa, pb, bonePaint);
      }
    }

    for (final type in pose.landmarks.keys) {
      final p = pt(type);
      if (p != null) canvas.drawCircle(p, 4, jointPaint);
    }
  }

  @override
  bool shouldRepaint(covariant PoseSkeletonPainter old) =>
      old.poses != poses || old.imageWidth != imageWidth || old.imageHeight != imageHeight;
}
