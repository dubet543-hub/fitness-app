import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'services/local_log_store.dart';
import 'services/motion_lab_sync.dart';
import 'services/running_findings.dart';
import 'models/motion_lab_models.dart';
import 'core/theme.dart';
import 'widgets/common_widgets.dart';
import 'widgets/pose_skeleton_painter.dart';
import 'services/entitlements.dart';
import 'widgets/feature_gate.dart';

// Which measurement algorithm and interpretation-threshold set produced a
// saved assessment's `findings` — stored alongside the assessment (server +
// local cache) so an app build that gets rebuilt with different formulas
// never silently reinterprets an old, already-saved result. An assessment
// saved without this (an older app build) is "legacy" — see
// MotionLabAssessment.isLegacy.
const String _kRunningAlgorithmVersion = 'running-v2-2026-11-27';
const String _kRunningThresholdVersion = 'running-thresholds-v1';

// ── Running Metrics Data Model ────────────────────────────────────────────────

class RunningMetrics {
  final double trunkLean;
  final double kneeDriver;
  final double hipDrop;
  final double armSwing;
  final double headPosition;
  final String footStrike;
  final double cadence;
  final double overallScore;

  const RunningMetrics({
    required this.trunkLean,
    required this.kneeDriver,
    required this.hipDrop,
    required this.armSwing,
    required this.headPosition,
    required this.footStrike,
    required this.cadence,
    required this.overallScore,
  });
}

class RunningResult {
  final String label;
  final String value;
  final String status; // 'good', 'fair', 'poor'
  final String feedback;

  const RunningResult({
    required this.label,
    required this.value,
    required this.status,
    required this.feedback,
  });
}

// ── Phase Enum ────────────────────────────────────────────────────────────────

enum _AnalysisPhase { setup, recording, processing, results, insufficientMotion }

// ── Main Running Analysis Screen ──────────────────────────────────────────────

class RunningAnalysisScreen extends StatefulWidget {
  const RunningAnalysisScreen({super.key});

  @override
  State<RunningAnalysisScreen> createState() => _RunningAnalysisScreenState();
}

class _RunningAnalysisScreenState extends State<RunningAnalysisScreen> with WidgetsBindingObserver {
  late _AnalysisPhase _phase;
  CameraController? _controller;
  Future<void>? _initializeControllerFuture;
  bool _isStreaming = false;
  bool _isBusy = false;
  int _frameCount = 0;

  // Latest detected pose, kept for the live skeleton overlay only — never
  // read by _extractMetrics or any biomechanics/motion-detection logic.
  List<Pose> _livePoses = [];
  double _liveImageWidth = 0;
  double _liveImageHeight = 0;
  String? _cameraError;
  bool _permissionDenied = false;

  // Camera controls
  double _currentZoom = 1.0;
  double _baseZoom = 1.0;
  double _minZoom = 1.0;
  double _maxZoom = 8.0;
  bool _isFlashOn = false;
  Offset? _focusPoint;

  // Metrics accumulators (lists to average across frames)
  final List<double> _trunkLeans = [];
  final List<double> _kneeDrives = [];
  final List<double> _hipDrops = [];
  final List<double> _armSwings = [];
  final List<double> _headPositions = [];
  final List<String> _footStrikes = [];

  // Scientific-accuracy upgrade (PART 5) — per-frame signals feeding
  // services/running_findings.dart's gait-event detection and Finding
  // catalogue. Parallel to the accumulators above (same append cadence,
  // one entry added per successfully-processed frame alongside them), plus
  // a real wall-clock timestamp per frame so cadence/step-time/stride-time
  // come from genuine elapsed time, not an assumed frame rate.
  final List<DateTime> _frameTimestamps = [];
  final List<double> _kneeFlexionAnglesForFindings = [];
  final List<double> _ankleHipHorizontalOffsets = [];
  final List<double> _footStrikeAngles = [];
  List<Finding> _findings = [];

  // Motion-validation accumulator — NOT a scoring metric, never shown as one
  // and never feeds RunningMetrics/overallScore. Tracks the hip's vertical
  // position each frame (normalized by torso height, so it's scale-
  // invariant across distance-from-camera) purely to tell "the athlete
  // actually ran" apart from "the athlete stood still in frame" before a
  // result is ever saved — running produces real vertical hip oscillation
  // stride to stride; standing still does not.
  final List<double> _hipVerticalPositions = [];
  static const double _kMinHipMotionRange = 0.03; // 3% of torso height

  late final PoseDetector _poseDetector;
  RunningMetrics? _results;
  DateTime? _assessedAt;
  DateTime? _lastAnalysisDate;

  // Backend sync state for the just-completed assessment — see
  // services/motion_lab_sync.dart. Independent of local saving, which
  // always succeeds on-device regardless of these.
  String? _idempotencyKey;
  bool _uploading = false;
  MotionLabUploadOutcome? _uploadOutcome;
  String? _uploadMessage;
  DateTime? _uploadNextAvailableAt;

  // Results saved on a previous visit that never got confirmed by the
  // server (backed out before upload finished, or the app closed while
  // offline). Checked once per visit to the setup screen; retried only on
  // an explicit tap, never automatically.
  List<Map<String, dynamic>> _pendingEntries = [];
  bool _retryingAllPending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _phase = _AnalysisPhase.setup;
    _initializeCamera();
    _loadLastAnalysis();
    _loadPendingEntries();
    _poseDetector = PoseDetector(
      options: PoseDetectorOptions(mode: PoseDetectionMode.stream),
    );
  }

  // Step 19C.14 Phase 5 — the OS can suspend/reclaim the native camera
  // session while backgrounded (phone call, notification, app switch),
  // leaving this CameraController believing it's still active. An
  // in-progress recording can't be meaningfully resumed after that, so it's
  // stopped and the athlete returns to setup to start a fresh capture,
  // rather than resuming into a camera session the OS already tore down.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (_controller == null) return;
      if (_isStreaming) {
        _isStreaming = false;
        _controller!.stopImageStream().catchError((_) {});
      }
      _controller!.dispose();
      _controller = null;
      if (mounted && _phase == _AnalysisPhase.recording) {
        setState(() => _phase = _AnalysisPhase.setup);
      }
    } else if (state == AppLifecycleState.resumed && _controller == null && _phase == _AnalysisPhase.setup) {
      _initializeCamera();
    }
  }

  Future<void> _loadPendingEntries() async {
    final pending = await LocalLogStore.unsyncedRunningEntries();
    if (mounted) setState(() => _pendingEntries = pending);
  }

  Future<void> _retryAllPendingEntries() async {
    if (_retryingAllPending || _pendingEntries.isEmpty) return;
    setState(() => _retryingAllPending = true);
    for (final entry in List.of(_pendingEntries)) {
      final key = entry['idempotencyKey'];
      final date = entry['date'];
      if (key is! String || date is! String) continue;
      final assessedAt = DateTime.tryParse(date);
      if (assessedAt == null) continue;
      try {
        // Older pending entries (saved before the scientific-accuracy
        // upgrade) simply have none of these keys — that absence is exactly
        // what marks the eventual upload as legacy server-side, never
        // fabricated here.
        final rawFindings = entry['findings'];
        final findings = rawFindings is List
            ? rawFindings
                .whereType<Map>()
                .map((f) => Finding.fromJson(f.cast<String, dynamic>()))
                .toList()
            : const <Finding>[];
        final rawCaptureQuality = entry['captureQuality'];
        await MotionLabSyncService.uploadRunning(
          idempotencyKey: key,
          assessedAt: assessedAt,
          results: RunningResults(
            trunkLean: _asDouble(entry['trunkLean']),
            kneeDrive: _asDouble(entry['kneeDrive']),
            hipDrop: _asDouble(entry['hipDrop']),
            armSwing: _asDouble(entry['armSwing']),
            headPosition: _asDouble(entry['headPosition']),
            footStrike: entry['footStrike'] as String? ?? '',
            cadence: _asDouble(entry['cadence']),
            overallScore: _asDouble(entry['overallScore']),
            findings: findings,
          ),
          algorithmVersion: entry['algorithmVersion'] as String?,
          thresholdVersion: entry['thresholdVersion'] as String?,
          captureQuality: rawCaptureQuality is Map ? rawCaptureQuality.cast<String, dynamic>() : null,
        );
      } catch (_) {
        // Best-effort — still-pending entries are simply reflected by the
        // reload below.
      }
    }
    await _loadPendingEntries();
    if (mounted) setState(() => _retryingAllPending = false);
  }

  static double _asDouble(dynamic v) => v is num ? v.toDouble() : 0.0;

  /// Real "recent analysis" indicator for the setup screen — the most
  /// recent saved entry's date, nothing invented.
  Future<void> _loadLastAnalysis() async {
    final history = await LocalLogStore.runningHistory();
    if (!mounted || history.isEmpty) return;
    final date = DateTime.tryParse(history.last['date'] as String? ?? '');
    if (date != null) setState(() => _lastAnalysisDate = date);
  }

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String _fmtRelativeDate(DateTime d) {
    final days = DateTime.now().difference(d).inDays;
    if (days <= 0) return 'today';
    if (days == 1) return 'yesterday';
    if (days < 7) return '$days days ago';
    return 'on ${d.day} ${_months[d.month - 1]}';
  }

  String _fmtAssessedDate(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';

  Widget _summaryTally(Color color, int count, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
    Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
    const SizedBox(width: 6),
    Text('$count $label', style: const TextStyle(fontSize: 12.5, color: kTextSecondary)),
  ]);

  Future<void> _initializeCamera() async {
    if (!await LocalLogStore.cameraConsent()) {
      if (mounted) {
        setState(() {
          _phase = _AnalysisPhase.setup;
          _cameraError = "Camera-based features are off.\nEnable them in Privacy & Security settings.";
          _permissionDenied = false;
        });
      }
      return;
    }
    try {
      final cameras = await availableCameras();
      final camera = cameras.isNotEmpty
          ? cameras.firstWhere(
              (c) => c.lensDirection == CameraLensDirection.back,
              orElse: () => cameras.first,
            )
          : null;
      if (camera == null) {
        setState(() {
          _phase = _AnalysisPhase.setup;
          _cameraError = "No camera found on this device";
        });
        return;
      }
      _controller = CameraController(
        camera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup:
            Platform.isAndroid ? ImageFormatGroup.nv21 : ImageFormatGroup.bgra8888,
      );
      _initializeControllerFuture = _controller!.initialize();
      await _initializeControllerFuture;
      _minZoom = await _controller!.getMinZoomLevel();
      _maxZoom = await _controller!.getMaxZoomLevel();
      if (mounted) setState(() { _cameraError = null; _permissionDenied = false; });
    } on CameraException catch (e) {
      if (!mounted) return;
      const deniedCodes = {'CameraAccessDenied', 'CameraAccessDeniedWithoutPrompt', 'CameraAccessRestricted'};
      setState(() {
        _permissionDenied = deniedCodes.contains(e.code);
        _cameraError = _permissionDenied
            ? "Camera access is turned off for SolidCore.\nEnable it in your device Settings to continue."
            : "Camera error: ${e.description ?? e.code}";
      });
    } catch (e) {
      if (mounted) setState(() => _cameraError = "Camera error: $e");
    }
  }

  Future<void> _retryCamera() async {
    setState(() { _cameraError = null; _permissionDenied = false; });
    await _initializeCamera();
  }

  Future<void> _switchCamera() async {
    if (_controller == null) return;
    final cameras = await availableCameras();
    if (cameras.length < 2) return;
    final currentDir = _controller!.description.lensDirection;
    final next = cameras.firstWhere(
      (c) => c.lensDirection != currentDir,
      orElse: () => cameras.first,
    );
    await _controller!.dispose();
    _controller = CameraController(
      next,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup:
          Platform.isAndroid ? ImageFormatGroup.nv21 : ImageFormatGroup.bgra8888,
    );
    await _controller!.initialize();
    _minZoom = await _controller!.getMinZoomLevel();
    _maxZoom = await _controller!.getMaxZoomLevel();
    if (mounted) setState(() => _currentZoom = 1.0);
  }

  Future<void> _setZoom(double zoom) async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    final clamped = zoom.clamp(_minZoom, _maxZoom);
    await _controller!.setZoomLevel(clamped);
    if (mounted) setState(() => _currentZoom = clamped);
  }

  Future<void> _toggleFlash() async {
    if (_controller == null) return;
    final next = _isFlashOn ? FlashMode.off : FlashMode.torch;
    await _controller!.setFlashMode(next);
    if (mounted) setState(() => _isFlashOn = !_isFlashOn);
  }

  Future<void> _onTapFocus(TapDownDetails details, BoxConstraints box) async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    final x = (details.localPosition.dx / box.maxWidth).clamp(0.0, 1.0);
    final y = (details.localPosition.dy / box.maxHeight).clamp(0.0, 1.0);
    try {
      await _controller!.setFocusPoint(Offset(x, y));
      await _controller!.setExposurePoint(Offset(x, y));
      if (!mounted) return;
      setState(() => _focusPoint = details.localPosition);
      await Future.delayed(const Duration(seconds: 2));
      if (mounted) setState(() => _focusPoint = null);
    } catch (_) {}
  }

  Future<void> _startRecording() async {
    _trunkLeans.clear();
    _kneeDrives.clear();
    _hipDrops.clear();
    _armSwings.clear();
    _headPositions.clear();
    _footStrikes.clear();
    _hipVerticalPositions.clear();
    _frameTimestamps.clear();
    _kneeFlexionAnglesForFindings.clear();
    _ankleHipHorizontalOffsets.clear();
    _footStrikeAngles.clear();
    _frameCount = 0;
    _isBusy = false;
    if (_controller == null || !_controller!.value.isInitialized) return;

    setState(() => _phase = _AnalysisPhase.recording);
    // Silent, fast frame analysis via the camera image stream — no per-frame
    // shutter sound or disk writes (the old takePicture loop caused the clicks).
    await _controller!.startImageStream(_processCameraImage);
    _isStreaming = true;
  }

  Future<void> _stopRecording() async {
    if (_isStreaming) {
      _isStreaming = false;
      try {
        await _controller!.stopImageStream();
      } catch (_) {}
    }
    setState(() => _phase = _AnalysisPhase.processing);
    await Future.delayed(const Duration(milliseconds: 300));
    _analyzeResults();
  }

  void _processCameraImage(CameraImage image) {
    if (_isBusy) return; // drop frames while a pose is being detected
    _isBusy = true;
    final inputImage = _inputImageFromCameraImage(image);
    if (inputImage == null) {
      _isBusy = false;
      return;
    }
    _poseDetector.processImage(inputImage).then((poses) {
      if (poses.isNotEmpty) {
        _extractMetrics(poses.first);
        if (mounted) {
          setState(() {
            _frameCount++;
            _livePoses = poses;
            _liveImageWidth = image.width.toDouble();
            _liveImageHeight = image.height.toDouble();
          });
        }
      }
    }).catchError((_) {}).whenComplete(() => _isBusy = false);
  }

  static const _orientations = {
    DeviceOrientation.portraitUp: 0,
    DeviceOrientation.landscapeLeft: 90,
    DeviceOrientation.portraitDown: 180,
    DeviceOrientation.landscapeRight: 270,
  };

  InputImage? _inputImageFromCameraImage(CameraImage image) {
    final ctrl = _controller;
    if (ctrl == null) return null;
    final camera = ctrl.description;
    final sensorOrientation = camera.sensorOrientation;

    InputImageRotation? rotation;
    if (Platform.isIOS) {
      rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
    } else if (Platform.isAndroid) {
      var rotationCompensation = _orientations[ctrl.value.deviceOrientation];
      if (rotationCompensation == null) return null;
      if (camera.lensDirection == CameraLensDirection.front) {
        rotationCompensation = (sensorOrientation + rotationCompensation) % 360;
      } else {
        rotationCompensation =
            (sensorOrientation - rotationCompensation + 360) % 360;
      }
      rotation = InputImageRotationValue.fromRawValue(rotationCompensation);
    }
    if (rotation == null) return null;

    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null ||
        (Platform.isAndroid && format != InputImageFormat.nv21) ||
        (Platform.isIOS && format != InputImageFormat.bgra8888)) {
      return null;
    }
    if (image.planes.length != 1) return null;
    final plane = image.planes.first;

    return InputImage.fromBytes(
      bytes: plane.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  void _extractMetrics(Pose pose) {
    // Extract key landmarks
    final lShoulder = pose.landmarks[PoseLandmarkType.leftShoulder];
    final rShoulder = pose.landmarks[PoseLandmarkType.rightShoulder];
    final lHip = pose.landmarks[PoseLandmarkType.leftHip];
    final rHip = pose.landmarks[PoseLandmarkType.rightHip];
    final lKnee = pose.landmarks[PoseLandmarkType.leftKnee];
    final rKnee = pose.landmarks[PoseLandmarkType.rightKnee];
    final lAnkle = pose.landmarks[PoseLandmarkType.leftAnkle];
    final rAnkle = pose.landmarks[PoseLandmarkType.rightAnkle];
    final lElbow = pose.landmarks[PoseLandmarkType.leftElbow];
    final rElbow = pose.landmarks[PoseLandmarkType.rightElbow];
    final lWrist = pose.landmarks[PoseLandmarkType.leftWrist];
    final rWrist = pose.landmarks[PoseLandmarkType.rightWrist];
    final lEar = pose.landmarks[PoseLandmarkType.leftEar];
    final rEar = pose.landmarks[PoseLandmarkType.rightEar];
    final lHeel = pose.landmarks[PoseLandmarkType.leftHeel];
    final rHeel = pose.landmarks[PoseLandmarkType.rightHeel];

    if (lShoulder == null || rShoulder == null || lHip == null || rHip == null) {
      return;
    }

    // Calculate trunk lean (shoulder-hip angle from vertical)
    final shoulderMid = Offset((lShoulder.x + rShoulder.x) / 2,
        (lShoulder.y + rShoulder.y) / 2);
    final hipMid =
        Offset((lHip.x + rHip.x) / 2, (lHip.y + rHip.y) / 2);
    final trunkVector = Offset(shoulderMid.dx - hipMid.dx, shoulderMid.dy - hipMid.dy);
    final verticalRef = Offset(0, -1); // Vertical upward in image coords
    final trunkAngle = _angleBetweenVectors(trunkVector, verticalRef);
    _trunkLeans.add(trunkAngle);

    // Motion validation only — see _hipVerticalPositions' own doc comment.
    final torsoHeightForMotion = (shoulderMid.dy - hipMid.dy).abs() + 1;
    _hipVerticalPositions.add(hipMid.dy / torsoHeightForMotion);
    // Kept exactly parallel to _hipVerticalPositions (one entry per
    // processed frame, same gate above) — services/running_findings.dart's
    // gait-event detection needs a real wall-clock time per sample to
    // derive genuine steps/min, not an assumed frame rate.
    _frameTimestamps.add(DateTime.now());

    // Real knee-flexion angle (hip–knee–ankle), ankle-ahead-of-hip offset,
    // and foot-strike angle — for services/running_findings.dart's Finding
    // catalogue. These are ADDITIVE signals for the new terminology layer
    // only; they never feed _kneeDrives/_hipDrops/etc. above, which stay
    // exactly as they were. NaN is the "not computable this frame" sentinel
    // (e.g. a landmark was briefly occluded) — kept parallel to
    // _frameTimestamps rather than skipped, so nearest-sample lookups stay
    // correctly aligned; see running_findings.dart's _nearestSample.
    final lFootIndex = pose.landmarks[PoseLandmarkType.leftFootIndex];
    _kneeFlexionAnglesForFindings.add(
      (lKnee != null && lAnkle != null)
          ? _angleBetweenThreePoints(lHip, lKnee, lAnkle)
          : double.nan,
    );
    _ankleHipHorizontalOffsets.add(
      (lKnee != null && lAnkle != null)
          ? (lAnkle.x - lHip.x) / (Offset(lHip.x - lAnkle.x, lHip.y - lAnkle.y).distance + 1)
          : double.nan,
    );
    _footStrikeAngles.add(
      (lHeel != null && lFootIndex != null)
          // Angle of the heel→forefoot line from horizontal, signed so a
          // forefoot-raised-above-heel (plantarflexed, forefoot strike)
          // reads negative and a heel-lower-than-forefoot (dorsiflexed,
          // rearfoot strike) reads positive — matching the footstrike-angle
          // convention cited in running_findings.dart.
          ? atan2(lHeel.y - lFootIndex.y, (lFootIndex.x - lHeel.x).abs() + 1) * 180 / pi
          : double.nan,
    );

    // Calculate knee drive (max knee height relative to hip)
    if (lKnee != null && rKnee != null) {
      final hipY = hipMid.dy;
      final lKneeHeight = (hipY - lKnee.y) / ((lHip.y - (lAnkle?.y ?? lHip.y)).abs() + 1);
      final rKneeHeight = (hipY - rKnee.y) / ((rHip.y - (rAnkle?.y ?? rHip.y)).abs() + 1);
      final avgKneeDrive = max(lKneeHeight, rKneeHeight) * 100;
      _kneeDrives.add(avgKneeDrive.clamp(0, 200));
    }

    // Calculate hip drop (vertical asymmetry)
    if (lHip != null && rHip != null) {
      final hipDiff = (lHip.y - rHip.y).abs();
      final bodyHeight = (hipMid.dy - (lShoulder.y + rShoulder.y) / 2).abs() + 1;
      final hipDropPercent = (hipDiff / bodyHeight) * 100;
      _hipDrops.add(hipDropPercent);
    }

    // Calculate arm swing (elbow angle)
    if (lElbow != null && lShoulder != null && lWrist != null) {
      final lElbowAngle =
          _angleBetweenThreePoints(lShoulder, lElbow, lWrist);
      _armSwings.add(lElbowAngle);
    }

    // Calculate head position relative to shoulder line
    if (lEar != null && rEar != null) {
      final earMid = Offset((lEar.x + rEar.x) / 2, (lEar.y + rEar.y) / 2);
      final headOffset = (earMid.dx - shoulderMid.dx).abs();
      final torsoHeight = (shoulderMid.dy - hipMid.dy).abs() + 1;
      final headDeviation = atan2(headOffset, torsoHeight) * 180 / pi;
      _headPositions.add(headDeviation);
    }

    // Determine foot strike pattern (heel vs midfoot vs forefoot)
    if (lHeel != null && lAnkle != null) {
      final heelY = lHeel.y;
      final ankleY = lAnkle.y;
      final diff = (heelY - ankleY).abs();
      if (diff > 15) {
        _footStrikes.add('heel');
      } else if (diff > 5) {
        _footStrikes.add('midfoot');
      } else {
        _footStrikes.add('forefoot');
      }
    }
  }

  /// True when the recording shows real running motion — vertical hip
  /// oscillation across the window stays at or above [_kMinHipMotionRange]
  /// (standing still produces far less). Requires enough frames to judge
  /// at all; too few is treated as "can't tell," not "ran" — same
  /// direction of caution as every other guard in this flow.
  bool get _hadSufficientMotion {
    if (_hipVerticalPositions.length < 15) return false;
    final minY = _hipVerticalPositions.reduce(min);
    final maxY = _hipVerticalPositions.reduce(max);
    return (maxY - minY) >= _kMinHipMotionRange;
  }

  void _analyzeResults() {
    if (!_hadSufficientMotion) {
      // Not enough real running motion detected — never save/upload a
      // "running form" result for a recording where the athlete was
      // essentially stationary. Nothing in the existing metric
      // calculations below runs or changes; this is a gate in front of
      // them, not a change to them.
      if (mounted) setState(() => _phase = _AnalysisPhase.insufficientMotion);
      return;
    }
    final trunkLean = (_trunkLeans.isNotEmpty
        ? _trunkLeans.reduce((a, b) => a + b) / _trunkLeans.length
        : 0.0) as double;
    final kneeDrive = (_kneeDrives.isNotEmpty
        ? _kneeDrives.reduce((a, b) => a + b) / _kneeDrives.length
        : 0.0) as double;
    final hipDrop = (_hipDrops.isNotEmpty
        ? _hipDrops.reduce((a, b) => a + b) / _hipDrops.length
        : 0.0) as double;
    final armSwing = (_armSwings.isNotEmpty
        ? _armSwings.reduce((a, b) => a + b) / _armSwings.length
        : 0.0) as double;
    final headPosition = (_headPositions.isNotEmpty
        ? _headPositions.reduce((a, b) => a + b) / _headPositions.length
        : 0.0) as double;

    final footStrikeMap = <String, int>{};
    for (final strike in _footStrikes) {
      footStrikeMap[strike] = (footStrikeMap[strike] ?? 0) + 1;
    }
    final dominantStrike = footStrikeMap.isEmpty
        ? 'unknown'
        : footStrikeMap.entries.reduce((a, b) => a.value > b.value ? a : b).key;

    // Cadence is now derived in services/running_findings.dart from real
    // detected foot-contact events and genuine elapsed wall-clock time —
    // never from processed-frame-count ÷ an assumed 10-second recording
    // length (the old formula here produced a near-constant number
    // regardless of how fast, or whether, the athlete actually moved). The
    // legacy `cadence` field below is still populated — the backend
    // validator still requires it and existing history/sync code still
    // reads it — but its value now comes from the SAME real measurement as
    // the `cadence` Finding, not a separate fabricated figure.
    final findings = computeRunningFindings(
      hipVerticalPositions: _hipVerticalPositions,
      frameTimestamps: _frameTimestamps,
      trunkLeans: _trunkLeans,
      kneeFlexionAngles: _kneeFlexionAnglesForFindings,
      ankleHipHorizontalOffsets: _ankleHipHorizontalOffsets,
      footStrikeAngles: _footStrikeAngles,
    );
    final cadenceFinding = findings.firstWhere((f) => f.id == 'cadence');
    final cadence = cadenceFinding.value ?? 0.0;
    _findings = findings;

    // Calculate overall score (0-100)
    int issueCount = 0;
    if (trunkLean > 10) issueCount += 2;
    if (trunkLean > 15) issueCount += 2;
    if (kneeDrive < 60) issueCount += 2;
    if (hipDrop > 8) issueCount += 2;
    if (armSwing.abs() - 90 > 20) issueCount += 1;
    if (headPosition > 8) issueCount += 1;

    final overallScore = max(0, 100 - (issueCount * 10)).toDouble();

    _results = RunningMetrics(
      trunkLean: trunkLean,
      kneeDriver: kneeDrive,
      hipDrop: hipDrop,
      armSwing: armSwing,
      headPosition: headPosition,
      footStrike: dominantStrike,
      cadence: cadence,
      overallScore: overallScore,
    );

    // Captured once so the on-screen summary and the saved history entry
    // always agree on exactly when this assessment happened.
    final now = DateTime.now();
    _assessedAt = now;

    // Generated and persisted BEFORE any network attempt, so a retry
    // (manual tap, or on returning to this screen after an app restart)
    // always reuses this exact key rather than minting a new one.
    final idempotencyKey = MotionLabSyncService.newIdempotencyKey();
    _idempotencyKey = idempotencyKey;

    // Informational capture-acceptance metadata — never consulted for
    // eligibility/cooldown, purely a record of what this recording achieved
    // (how many frames/strides the findings above were actually derived
    // from), so a reviewer can tell a well-supported result from a thin one.
    final captureQuality = {
      'view': 'side',
      'frameCount': _frameCount,
      'stepEventsDetected': detectStepEvents(
        hipVerticalPositions: _hipVerticalPositions,
        timestamps: _frameTimestamps,
      ).length,
    };

    unawaited(LocalLogStore.addRunningEntry({
      'date': now.toIso8601String(),
      'trunkLean': trunkLean,
      'kneeDrive': kneeDrive,
      'hipDrop': hipDrop,
      'armSwing': armSwing,
      'headPosition': headPosition,
      'footStrike': dominantStrike,
      'cadence': cadence,
      'overallScore': overallScore,
      'idempotencyKey': idempotencyKey,
      'syncStatus': 'pending',
      'findings': _findings.map((f) => f.toJson()).toList(),
      'algorithmVersion': _kRunningAlgorithmVersion,
      'thresholdVersion': _kRunningThresholdVersion,
      'captureQuality': captureQuality,
    }).then((_) => _uploadToServer(
          idempotencyKey: idempotencyKey,
          assessedAt: now,
          trunkLean: trunkLean,
          kneeDrive: kneeDrive,
          hipDrop: hipDrop,
          armSwing: armSwing,
          headPosition: headPosition,
          footStrike: dominantStrike,
          cadence: cadence,
          overallScore: overallScore,
          findings: _findings,
          algorithmVersion: _kRunningAlgorithmVersion,
          thresholdVersion: _kRunningThresholdVersion,
          captureQuality: captureQuality,
        )));

    if (mounted) setState(() => _phase = _AnalysisPhase.results);
  }

  /// Uploads this one completed assessment, reusing [idempotencyKey]
  /// exactly as generated at save time. Never throws — every outcome,
  /// including an unreachable backend, updates the status row rather than
  /// surfacing an error dialog; the result is already safe on this device
  /// either way.
  Future<void> _uploadToServer({
    required String idempotencyKey,
    required DateTime assessedAt,
    required double trunkLean,
    required double kneeDrive,
    required double hipDrop,
    required double armSwing,
    required double headPosition,
    required String footStrike,
    required double cadence,
    required double overallScore,
    List<Finding> findings = const [],
    String? algorithmVersion,
    String? thresholdVersion,
    Map<String, dynamic>? captureQuality,
  }) async {
    if (mounted) setState(() => _uploading = true);
    final result = await MotionLabSyncService.uploadRunning(
      idempotencyKey: idempotencyKey,
      assessedAt: assessedAt,
      results: RunningResults(
        trunkLean: trunkLean,
        kneeDrive: kneeDrive,
        hipDrop: hipDrop,
        armSwing: armSwing,
        headPosition: headPosition,
        footStrike: footStrike,
        cadence: cadence,
        overallScore: overallScore,
        findings: findings,
      ),
      algorithmVersion: algorithmVersion,
      thresholdVersion: thresholdVersion,
      captureQuality: captureQuality,
    );
    if (!mounted) return;
    setState(() {
      _uploading = false;
      _uploadOutcome = result.outcome;
      _uploadMessage = result.message;
      _uploadNextAvailableAt = result.nextAvailableAt;
    });
  }

  /// Manual retry only — never called automatically. Reuses the same
  /// idempotency key and the same already-computed results.
  Future<void> _retryUpload() async {
    final key = _idempotencyKey;
    final r = _results;
    final at = _assessedAt;
    if (key == null || r == null || at == null || _uploading) return;
    await _uploadToServer(
      idempotencyKey: key,
      assessedAt: at,
      trunkLean: r.trunkLean,
      kneeDrive: r.kneeDriver,
      hipDrop: r.hipDrop,
      armSwing: r.armSwing,
      headPosition: r.headPosition,
      footStrike: r.footStrike,
      cadence: r.cadence,
      overallScore: r.overallScore,
      findings: _findings,
      algorithmVersion: _kRunningAlgorithmVersion,
      thresholdVersion: _kRunningThresholdVersion,
    );
  }

  void _reset() {
    setState(() {
      _phase = _AnalysisPhase.setup;
      _lastAnalysisDate = _assessedAt ?? _lastAnalysisDate;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_isStreaming) {
      _isStreaming = false;
      _controller?.stopImageStream().catchError((_) {});
    }
    _controller?.dispose();
    _poseDetector.close();
    super.dispose();
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  double _angleBetweenVectors(Offset v1, Offset v2) {
    final dot = v1.dx * v2.dx + v1.dy * v2.dy;
    final mag1 = sqrt(v1.dx * v1.dx + v1.dy * v1.dy);
    final mag2 = sqrt(v2.dx * v2.dx + v2.dy * v2.dy);
    if (mag1 == 0 || mag2 == 0) return 0;
    return acos((dot / (mag1 * mag2)).clamp(-1.0, 1.0)) * 180 / pi;
  }

  double _angleBetweenThreePoints(
      PoseLandmark a, PoseLandmark vertex, PoseLandmark b) {
    final v1 = Offset(a.x - vertex.x, a.y - vertex.y);
    final v2 = Offset(b.x - vertex.x, b.y - vertex.y);
    final dot = v1.dx * v2.dx + v1.dy * v2.dy;
    final mag1 = sqrt(v1.dx * v1.dx + v1.dy * v1.dy);
    final mag2 = sqrt(v2.dx * v2.dx + v2.dy * v2.dy);
    if (mag1 == 0 || mag2 == 0) return 0;
    return acos((dot / (mag1 * mag2)).clamp(-1.0, 1.0)) * 180 / pi;
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'good':
        return kSuccess;
      case 'fair':
        return kWarn;
      case 'poor':
        return kDanger;
      default:
        return kTextSecondary;
    }
  }

  String _getMetricStatus(String metric, double value) {
    switch (metric) {
      case 'trunk_lean':
        if (value < 5) return 'fair';
        if (value <= 10) return 'good';
        return 'poor';
      case 'knee_drive':
        if (value >= 80) return 'good';
        if (value >= 60) return 'fair';
        return 'poor';
      case 'hip_drop':
        if (value < 5) return 'good';
        if (value < 8) return 'fair';
        return 'poor';
      case 'arm_swing':
        final diff = (value - 90).abs();
        if (diff < 15) return 'good';
        if (diff < 25) return 'fair';
        return 'poor';
      case 'head_position':
        if (value < 5) return 'good';
        if (value < 10) return 'fair';
        return 'poor';
      default:
        return 'fair';
    }
  }

  String _getMetricFeedback(String metric, double value) {
    switch (metric) {
      case 'trunk_lean':
        if (value < 5) {
          return "Increase forward lean slightly for efficiency";
        } else if (value <= 10) {
          return "Excellent trunk angle—optimal for distance running";
        } else if (value <= 15) {
          return "Moderate forward lean—watch for excessive flexion";
        } else {
          return "Reduce forward lean to prevent lower back stress";
        }
      case 'knee_drive':
        if (value >= 80) {
          return "Strong knee drive—good power generation";
        } else if (value >= 60) {
          return "Adequate knee height—focus on hip flexor strength";
        } else {
          return "Low knee drive—increase hip flexor activation";
        }
      case 'hip_drop':
        if (value < 5) {
          return "Excellent pelvic stability—strong glutes";
        } else if (value < 8) {
          return "Minor hip drop—core strengthening recommended";
        } else {
          return "Significant hip drop—prioritize glute med training";
        }
      case 'arm_swing':
        if ((value - 90).abs() < 15) {
          return "Good elbow angle—efficient arm mechanics";
        } else if ((value - 90).abs() < 25) {
          return "Slightly tense arms—relax shoulder tension";
        } else {
          return "Excessive arm angle—focus on relaxed running";
        }
      case 'head_position':
        if (value < 5) {
          return "Neutral head position—good spinal alignment";
        } else if (value < 10) {
          return "Mild forward head—maintain neutral cervical spine";
        } else {
          return "Excessive forward head—look straight ahead";
        }
      default:
        return "";
    }
  }

  @override
  Widget build(BuildContext context) => FeatureGuard(
      feature: FeatureKeys.running, child: _gatedBody(context));

  Widget _gatedBody(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: const Text("Running analysis"),
      ),
      body: _phase == _AnalysisPhase.setup
          ? _buildSetupPhase()
          : _phase == _AnalysisPhase.recording
              ? _buildRecordingPhase()
              : _phase == _AnalysisPhase.processing
                  ? _buildProcessingPhase()
                  : _phase == _AnalysisPhase.insufficientMotion
                      ? _buildInsufficientMotionPhase()
                      : _buildResultsPhase(),
    );
  }

  // ── Setup Phase ───────────────────────────────────────────────────────────

  Widget _buildSetupPhase() {
    if (_cameraError != null) {
      return CameraErrorView(
        message: _cameraError!,
        showSettingsButton: _permissionDenied,
        onRetry: _retryCamera,
      );
    }
    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 24),
      children: [
        Semantics(
          header: true,
          child: const Text(
            "Running form analysis",
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.4),
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          "Record a 10-second running session from the side view",
          style: TextStyle(fontSize: 15, color: kTextSecondary, height: 1.4),
        ),
        const SizedBox(height: 4),
        const Text(
          "Measures trunk lean, knee drive, hip drop, arm swing, head position, "
          "foot strike and estimated cadence from your running form.",
          style: TextStyle(fontSize: 13, color: kTextSecondary, height: 1.4),
        ),
        if (_lastAnalysisDate != null) ...[
          const SizedBox(height: 10),
          Row(children: [
            const Icon(Icons.history_rounded, size: 15, color: kTextSecondary),
            const SizedBox(width: 6),
            Text('Last analyzed ${_fmtRelativeDate(_lastAnalysisDate!)}',
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: kTextSecondary)),
          ]),
        ],
        if (_pendingEntries.isNotEmpty) ...[
          const SizedBox(height: 10),
          _buildPendingSyncBanner(),
        ],
        const SizedBox(height: 24),
        _buildInstructionCard(
          icon: Icons.videocam_outlined,
          title: "Camera setup",
          items: [
            "Position phone at hip height",
            "Film from the side (perpendicular to running path)",
            "Ensure full body is visible",
            "Good lighting is essential",
          ],
        ),
        const SizedBox(height: 12),
        _buildInstructionCard(
          icon: Icons.directions_run_rounded,
          title: "Running tips",
          items: [
            "Run at steady, comfortable pace",
            "Maintain natural running form",
            "Record 8-10 strides for analysis",
            "Clear background works best",
          ],
        ),
        const SizedBox(height: 28),
        ElevatedButton.icon(
          onPressed: _controller == null
              ? null
              : () {
                  hapticConfirm();
                  _startRecording();
                },
          icon: const Icon(Icons.camera_alt_outlined, size: 20),
          label: const Text("Start recording"),
        ),
      ],
    );
  }

  /// Minimal status row for results saved on this device but never
  /// confirmed by the server — same visual language used for Posture's
  /// equivalent row (kWarn icon, kTextSecondary caption, kAccent tap
  /// target), so Running doesn't invent a second one.
  Widget _buildPendingSyncBanner() {
    final count = _pendingEntries.length;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(kRadius),
        border: Border.all(color: kBorder, width: 0.6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.cloud_off_rounded, size: 16, color: kWarn),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                count == 1
                    ? '1 previous result not yet synced'
                    : '$count previous results not yet synced',
                style: const TextStyle(color: kTextSecondary, fontSize: 13),
              ),
            ),
            if (_retryingAllPending)
              const SizedBox(
                width: 14, height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: kTextSecondary),
              )
            else
              GestureDetector(
                onTap: _retryAllPendingEntries,
                child: const Text('Retry',
                    style: TextStyle(color: kAccent, fontSize: 13, fontWeight: FontWeight.w600)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildInstructionCard({
    required IconData icon,
    required String title,
    required List<String> items,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
      decoration: BoxDecoration(
        color: kCard,
        border: Border.all(color: kBorder, width: 0.6),
        borderRadius: BorderRadius.circular(kRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: kTextSecondary, size: 20),
              const SizedBox(width: 10),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: kTextPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...items.map((item) => Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 12, 0),
                  child: Container(
                    width: 4,
                    height: 4,
                    decoration: const BoxDecoration(color: kTextMuted, shape: BoxShape.circle),
                  ),
                ),
                Expanded(
                  child: Text(
                    item,
                    style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4),
                  ),
                ),
              ],
            ),
          )),
        ],
      ),
    );
  }

  // ── Recording Phase ───────────────────────────────────────────────────────

  Widget _buildRecordingPhase() {
    if (_controller == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return LayoutBuilder(builder: (context, constraints) {
      return GestureDetector(
        onScaleStart: (_) => _baseZoom = _currentZoom,
        onScaleUpdate: (d) => _setZoom(_baseZoom * d.scale),
        onTapDown: (d) => _onTapFocus(d, constraints),
        child: Stack(
          fit: StackFit.expand,
          children: [
            FullBleedCameraPreview(
              controller: _controller!,
              screenSize: constraints.biggest,
              child: CustomPaint(
                painter: PoseSkeletonPainter(
                  poses: _livePoses,
                  imageWidth: _liveImageWidth,
                  imageHeight: _liveImageHeight,
                ),
              ),
            ),

            // Tap-to-focus ring
            if (_focusPoint != null)
              Positioned(
                left: _focusPoint!.dx - 28,
                top: _focusPoint!.dy - 28,
                child: Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    border: Border.all(color: kWarn, width: 1.5),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),

            // ── Top bar ───────────────────────────────────────────────
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _CamIconButton(
                        icon: Icons.flip_camera_ios_rounded,
                        onTap: _switchCamera,
                      ),
                      // Recording status pill
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                          color: kCameraScrim,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.fiber_manual_record,
                                color: kDanger, size: 10),
                            const SizedBox(width: 5),
                            Text(
                              "$_frameCount fr  •  ${(_frameCount * 0.2).toStringAsFixed(1)}s",
                              style: TextStyle(
                                  color: kOnCamera, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      _CamIconButton(
                        icon: _isFlashOn
                            ? Icons.flashlight_on_rounded
                            : Icons.flashlight_off_rounded,
                        onTap: _toggleFlash,
                        active: _isFlashOn,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // ── Right-side zoom controls ───────────────────────────────
            Positioned(
              right: 10,
              top: 0,
              bottom: 0,
              child: Center(
                child: _ZoomControls(
                  zoom: _currentZoom,
                  minZoom: _minZoom,
                  maxZoom: _maxZoom,
                  onZoomIn: () => _setZoom(_currentZoom + 0.1),
                  onZoomOut: () => _setZoom(_currentZoom - 0.1),
                ),
              ),
            ),

            // ── Bottom stop button ────────────────────────────────────
            Positioned(
              bottom: 40,
              left: 0,
              right: 0,
              child: Center(
                child: Column(
                  children: [
                    GestureDetector(
                      onTap: _stopRecording,
                      child: Container(
                        width: 68,
                        height: 68,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: kOnCamera, width: 3),
                        ),
                        padding: const EdgeInsets.all(5),
                        child: Container(
                          decoration: BoxDecoration(
                            color: kDanger,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text("Stop Recording",
                        style:
                            TextStyle(color: kOnCameraSoft, fontSize: 12)),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    });
  }

  // ── Processing Phase ──────────────────────────────────────────────────────

  Widget _buildProcessingPhase() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CircularProgressIndicator(strokeWidth: 2, color: kAccent),
          const SizedBox(height: 16),
          Text(
            "Analyzing $_frameCount frames...",
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary),
          ),
          const SizedBox(height: 4),
          const Text(
            "Usually takes a moment",
            style: TextStyle(fontSize: 13, color: kTextSecondary),
          ),
        ],
      ),
    );
  }

  // ── Insufficient Motion Phase ────────────────────────────────────────────

  Widget _buildInsufficientMotionPhase() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.directions_run_rounded, size: 40, color: kTextMuted),
            const SizedBox(height: 16),
            const Text(
              "Not enough running motion detected",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.2),
            ),
            const SizedBox(height: 6),
            const Text(
              "This recording didn't show enough movement to analyse running form. Make sure you're actually running (in place or on a treadmill) for the full recording, then try again.",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () {
                hapticConfirm();
                setState(() => _phase = _AnalysisPhase.setup);
              },
              child: const Text('Try Again'),
            ),
          ],
        ),
      ),
    );
  }

  // ── Results Phase ─────────────────────────────────────────────────────────

  Widget _buildResultsPhase() {
    if (_results == null) {
      return const Center(child: CircularProgressIndicator());
    }

    // "(left)" / "(left foot)" — these two are genuinely only measured from
    // the left limb (confirmed in _extractMetrics: right-side landmarks are
    // extracted but never used), so the label says so rather than implying
    // a bilateral measurement that was never made.
    final metrics = [
      ('trunk_lean', 'Trunk lean', "${_results!.trunkLean.toStringAsFixed(1)}°"),
      ('knee_drive', 'Knee drive', "${_results!.kneeDriver.toStringAsFixed(0)}%"),
      ('hip_drop', 'Hip drop', "${_results!.hipDrop.toStringAsFixed(1)}%"),
      ('arm_swing', 'Arm swing (left)', "${_results!.armSwing.toStringAsFixed(1)}°"),
      ('head_position', 'Head position', "${_results!.headPosition.toStringAsFixed(1)}°"),
    ];

    final footStatus = _results!.footStrike == 'midfoot' ? 'good' : 'fair';
    final cadenceStatus =
        _results!.cadence >= 160 && _results!.cadence <= 180 ? 'good' : 'fair';
    final footLabel = _results!.footStrike.isEmpty
        ? _results!.footStrike
        : '${_results!.footStrike[0].toUpperCase()}${_results!.footStrike.substring(1)}';

    final cards = <Widget>[
      ...metrics.map((m) {
        final status = _getMetricStatus(m.$1, double.parse(m.$3.replaceAll(RegExp(r'[^0-9.]'), '')));
        final feedback = _getMetricFeedback(m.$1, double.parse(m.$3.replaceAll(RegExp(r'[^0-9.]'), '')));
        return _MetricCard(
          label: m.$2,
          value: m.$3,
          status: status,
          feedback: feedback,
          statusColor: _statusColor(status),
        );
      }),

      // Foot strike
      _MetricCard(
        label: "Foot strike (left foot)",
        value: footLabel,
        status: footStatus,
        feedback: _getFootStrikeFeedback(_results!.footStrike),
        statusColor: _statusColor(footStatus),
      ),

      // Cadence
      _MetricCard(
        label: "Estimated cadence",
        value: "${_results!.cadence.toStringAsFixed(0)} steps/min",
        status: cadenceStatus,
        feedback: _getStrikeFeedback(_results!.cadence),
        statusColor: _statusColor(cadenceStatus),
        caption: "Approximated from how many frames detected a pose during "
            "recording, not a direct stride count.",
      ),
    ];

    final allStatuses = [
      ...metrics.map((m) => _getMetricStatus(m.$1, double.parse(m.$3.replaceAll(RegExp(r'[^0-9.]'), '')))),
      footStatus,
      cadenceStatus,
    ];
    final goodCount = allStatuses.where((s) => s == 'good').length;
    final fairCount = allStatuses.where((s) => s == 'fair').length;
    final poorCount = allStatuses.where((s) => s == 'poor').length;

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 24),
      children: [
        // Assessment summary — real date (captured once, shared with the
        // saved history entry) and a tally of the statuses already computed
        // for each card below, not a new judgement.
        const Text('RUNNING SUMMARY',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 1.1, color: kTextSecondary)),
        const SizedBox(height: 4),
        Text(
          'Running form analysis${_assessedAt == null ? '' : ' · ${_fmtAssessedDate(_assessedAt!)}'} · ${allStatuses.length} measurements',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: kTextPrimary),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 14, runSpacing: 6, children: [
          if (goodCount > 0) _summaryTally(kSuccess, goodCount, 'good'),
          if (fairCount > 0) _summaryTally(kWarn, fairCount, 'fair'),
          if (poorCount > 0) _summaryTally(kDanger, poorCount, 'poor'),
        ]),
        const SizedBox(height: 6),
        _buildSyncStatusRow(),
        const SizedBox(height: 16),

        // Scientific findings (PART 5/7) — the primary content: each
        // biomechanical term with its measured value, evidence-based
        // interpretation, confidence and limitations. Never a single
        // artificial overall score as the headline, so this comes before
        // the legacy composite score below.
        if (_findings.isNotEmpty) ...[
          const SectionHeader("Findings"),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: kCard,
              border: Border.all(color: kBorder, width: 0.6),
              borderRadius: BorderRadius.circular(kRadius),
            ),
            child: Column(
              children: [
                for (int i = 0; i < _findings.length; i++) ...[
                  if (i > 0)
                    const Padding(
                      padding: EdgeInsets.only(left: 16),
                      child: Divider(height: 0.6, thickness: 0.6, color: kBorder),
                    ),
                  _FindingCard(finding: _findings[i]),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],

        // Overall score — a legacy composite heuristic kept for continuity
        // with earlier saved history, not the primary interpretation layer
        // above.
        Container(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          decoration: BoxDecoration(
            color: kCard,
            border: Border.all(color: kBorder, width: 0.6),
            borderRadius: BorderRadius.circular(kRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                "Overall form score (legacy heuristic)",
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: kTextSecondary),
              ),
              const SizedBox(height: 6),
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: _results!.overallScore.toStringAsFixed(0),
                    style: const TextStyle(
                      fontSize: 48,
                      fontWeight: FontWeight.w700,
                      color: kTextPrimary,
                      letterSpacing: -1.0,
                      height: 1.05,
                    ),
                  ),
                  const TextSpan(
                    text: " /100",
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextSecondary),
                  ),
                ]),
              ),
              const SizedBox(height: 6),
              Text(
                _getScoreInterpretation(_results!.overallScore),
                style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        // Per-metric breakdown
        const SectionHeader("Breakdown"),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: kCard,
            border: Border.all(color: kBorder, width: 0.6),
            borderRadius: BorderRadius.circular(kRadius),
          ),
          child: Column(
            children: [
              for (int i = 0; i < cards.length; i++) ...[
                if (i > 0)
                  const Padding(
                    padding: EdgeInsets.only(left: 16),
                    child: Divider(height: 0.6, thickness: 0.6, color: kBorder),
                  ),
                cards[i],
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Consult-specialist advisory
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: kCard,
            borderRadius: BorderRadius.circular(kRadiusSm),
            border: Border.all(color: kBorder, width: 0.6),
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.medical_services_outlined, color: kTextSecondary, size: 20),
              SizedBox(width: 12),
              Expanded(
                child: Text(
                  'This analysis flags running-form defaults only. Consult a Physiotherapist or SNC coach to address them.',
                  style: TextStyle(fontSize: 13, color: kTextSecondary, height: 1.4),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),

        ElevatedButton.icon(
          onPressed: () {
            hapticConfirm();
            _reset();
          },
          icon: const Icon(Icons.refresh_rounded, size: 20),
          label: const Text("Analyze another run"),
        ),
      ],
    );
  }

  String _getScoreInterpretation(double score) {
    if (score >= 85) return "Excellent form—great running mechanics!";
    if (score >= 70) return "Good form—minor adjustments recommended";
    if (score >= 55) return "Fair form—focus on key improvements";
    return "Significant form issues—consult a running coach";
  }

  String _getFootStrikeFeedback(String strike) {
    switch (strike) {
      case 'heel':
        return "Heel striking—consider transitioning to midfoot for efficiency";
      case 'midfoot':
        return "Optimal midfoot strike—excellent efficiency and power transfer";
      case 'forefoot':
        return "Forefoot striking—suitable for sprinting, high cadence running";
      default:
        return "Foot strike pattern detected";
    }
  }

  String _getStrikeFeedback(double cadence) {
    if (cadence >= 160 && cadence <= 180) {
      return "Optimal cadence—good stride turnover";
    } else if (cadence < 160) {
      return "Low cadence—increase step rate to reduce impact";
    } else {
      return "High cadence—may indicate short strides, focus on power";
    }
  }

  /// The one status row this screen adds for backend sync — same visual
  /// language as Posture's equivalent row (kSuccess/kWarn icon,
  /// kTextSecondary caption, kAccent tap target), no new surfaces.
  Widget _buildSyncStatusRow() {
    late final IconData icon;
    late final Color iconColor;
    late final String label;
    Widget? trailing;

    if (_uploading) {
      icon = Icons.cloud_upload_outlined;
      iconColor = kTextSecondary;
      label = 'Saving to your account…';
    } else {
      switch (_uploadOutcome) {
        case MotionLabUploadOutcome.synced:
          icon = Icons.check_circle_rounded;
          iconColor = kSuccess;
          label = 'Saved to history · Synced';
        case MotionLabUploadOutcome.pendingRetryable:
          icon = Icons.cloud_off_rounded;
          iconColor = kWarn;
          label = 'Saved on this device · Not yet synced';
          trailing = GestureDetector(
            onTap: _retryUpload,
            child: const Text('Retry',
                style: TextStyle(color: kAccent, fontSize: 13, fontWeight: FontWeight.w600)),
          );
        case MotionLabUploadOutcome.rejected:
          icon = Icons.info_outline_rounded;
          iconColor = kWarn;
          label = 'Saved on this device · ${_rejectionLabel()}';
        case null:
          icon = Icons.check_circle_rounded;
          iconColor = kSuccess;
          label = 'Saved to history';
      }
    }

    final row = Row(
      children: [
        Icon(icon, size: 16, color: iconColor),
        const SizedBox(width: 6),
        Expanded(
          child: Text(label, style: const TextStyle(color: kTextSecondary, fontSize: 13)),
        ),
        if (trailing != null) trailing,
      ],
    );
    final message = _uploadMessage;
    return message == null ? row : Tooltip(message: message, child: row);
  }

  /// A short, safe-to-show explanation for a policy rejection — never the
  /// raw server error text.
  String _rejectionLabel() {
    final next = _uploadNextAvailableAt;
    if (next != null) {
      final days = next.difference(DateTime.now()).inDays;
      if (days > 0) return 'Available again in $days day${days == 1 ? '' : 's'}';
      return 'Available again soon';
    }
    return 'Not available for your account right now';
  }
}

// ── Shared camera control widgets ─────────────────────────────────────────────

class _CamIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final bool active;

  const _CamIconButton({
    required this.icon,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: active
              ? kTextPrimary.withValues(alpha: 0.9)
              : kOnAccent.withValues(alpha: 0.45),
          shape: BoxShape.circle,
        ),
        child: Icon(
          icon,
          size: 22,
          color: active ? kOnAccent : kTextPrimary,
        ),
      ),
    );
  }
}

class _ZoomControls extends StatelessWidget {
  final double zoom;
  final double minZoom;
  final double maxZoom;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;

  const _ZoomControls({
    required this.zoom,
    required this.minZoom,
    required this.maxZoom,
    required this.onZoomIn,
    required this.onZoomOut,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ZoomBtn(icon: Icons.add_rounded, onTap: zoom < maxZoom ? onZoomIn : null),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: kOnAccent.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            "${zoom.toStringAsFixed(1)}×",
            style: TextStyle(
              color: kTextPrimary,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(height: 6),
        _ZoomBtn(icon: Icons.remove_rounded, onTap: zoom > minZoom ? onZoomOut : null),
      ],
    );
  }
}

class _ZoomBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  const _ZoomBtn({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: kOnAccent.withValues(alpha: 0.45),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 18,
            color: onTap != null ? kTextPrimary : kTextMuted),
      ),
    );
  }
}

// ── Finding Card Widget (scientific-accuracy upgrade) ──────────────────────────

Color _interpretationColor(FindingInterpretation s) => switch (s) {
      FindingInterpretation.withinReference => kSuccess,
      FindingInterpretation.possibleDeviation => kWarn,
      FindingInterpretation.reviewSuggested => kWarn,
      FindingInterpretation.inconclusive => kTextMuted,
      FindingInterpretation.unavailable => kTextMuted,
    };

String _interpretationLabel(FindingInterpretation s) => switch (s) {
      FindingInterpretation.withinReference => 'Within reference range',
      FindingInterpretation.possibleDeviation => 'Possible deviation',
      FindingInterpretation.reviewSuggested => 'Review suggested',
      FindingInterpretation.inconclusive => 'Inconclusive',
      FindingInterpretation.unavailable => 'Measurement unavailable',
    };

String _confidenceLabel(FindingConfidence c) => switch (c) {
      FindingConfidence.high => 'High confidence',
      FindingConfidence.moderate => 'Moderate confidence',
      FindingConfidence.low => 'Low confidence',
      FindingConfidence.unavailable => 'Confidence unavailable',
    };

/// One structured Finding — biomechanical term, measured value, evidence-
/// based interpretation, and an expandable technical-details section
/// (formula/landmarks/reference/limitations) per PART 7's results-screen
/// spec. Never collapses a finding into a single pass/fail judgement beyond
/// the 5-state [FindingInterpretation] the finding itself carries.
class _FindingCard extends StatefulWidget {
  final Finding finding;
  const _FindingCard({required this.finding});

  @override
  State<_FindingCard> createState() => _FindingCardState();
}

class _FindingCardState extends State<_FindingCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final f = widget.finding;
    final color = _interpretationColor(f.interpretationState);
    final valueText = f.value == null ? '—' : '${f.value!.toStringAsFixed(1)}${f.unit.isEmpty ? '' : ' ${f.unit}'}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(f.label,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: kTextPrimary)),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(_interpretationLabel(f.interpretationState),
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kTextSecondary)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(valueText,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.4)),
            ],
          ),
          const SizedBox(height: 8),
          Text(f.interpretationText, style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4)),
          const SizedBox(height: 6),
          Text(_confidenceLabel(f.confidence), style: const TextStyle(fontSize: 12, color: kTextMuted)),
          const SizedBox(height: 8),
          GestureDetector(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_expanded ? 'Hide technical details' : 'Technical details',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kAccent)),
                Icon(_expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: kAccent),
              ],
            ),
          ),
          if (_expanded) ...[
            const SizedBox(height: 8),
            if (f.formula.isNotEmpty) _TechnicalRow(label: 'Formula', value: f.formula),
            if (f.landmarksUsed.isNotEmpty) _TechnicalRow(label: 'Landmarks used', value: f.landmarksUsed.join(', ')),
            if (f.referenceSource.isNotEmpty) _TechnicalRow(label: 'Reference source', value: f.referenceSource),
            if (f.limitations.isNotEmpty) _TechnicalRow(label: 'Limitations', value: f.limitations),
          ],
        ],
      ),
    );
  }
}

class _TechnicalRow extends StatelessWidget {
  final String label;
  final String value;
  const _TechnicalRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label.toUpperCase(),
                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, letterSpacing: 0.6, color: kTextMuted)),
            const SizedBox(height: 2),
            Text(value, style: const TextStyle(fontSize: 12.5, color: kTextSecondary, height: 1.35)),
          ],
        ),
      );
}

// ── Metric Card Widget ────────────────────────────────────────────────────────

class _MetricCard extends StatelessWidget {
  final String label;
  final String value;
  final String status;
  final String feedback;
  final Color statusColor;
  final String? caption;

  const _MetricCard({
    required this.label,
    required this.value,
    required this.status,
    required this.feedback,
    required this.statusColor,
    this.caption,
  });

  @override
  Widget build(BuildContext context) {
    final statusWord =
        status.isEmpty ? status : '${status[0].toUpperCase()}${status.substring(1)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: kTextPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          statusWord,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kTextSecondary),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: kTextPrimary,
                  letterSpacing: -0.4,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            feedback,
            style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4),
          ),
          if (caption != null) ...[
            const SizedBox(height: 4),
            Text(
              caption!,
              style: const TextStyle(fontSize: 12, color: kTextMuted, height: 1.3),
            ),
          ],
        ],
      ),
    );
  }
}
