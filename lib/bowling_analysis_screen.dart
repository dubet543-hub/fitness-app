import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'services/local_log_store.dart';
import 'services/motion_lab_sync.dart';
import 'services/bowling_findings.dart';
import 'models/motion_lab_models.dart';
import 'core/theme.dart';
import 'widgets/common_widgets.dart';
import 'widgets/pose_skeleton_painter.dart';
import 'services/entitlements.dart';
import 'widgets/feature_gate.dart';

/// Current measurement algorithm / interpretation-threshold set — bumped
/// whenever the Finding catalogue or its formulas change. Sent with every
/// new assessment (see _computeResults); an older/legacy assessment has no
/// such field at all (see MotionLabAssessment.isLegacy).
const String kBowlingAlgorithmVersion = 'bowling-v2-2026-11-27';
const String kBowlingThresholdVersion = 'bowling-thresholds-v1-2026-11-27';

// ── Enums ─────────────────────────────────────────────────────────────────────

enum BowlingType { fast, spin }

enum _Phase { typeSelect, setup, recording, processing, results, insufficientMotion }

// ── Data ──────────────────────────────────────────────────────────────────────

class _BowlingMetrics {
  final BowlingType type;
  final double trunkLean;
  final double armArc;
  final double frontKnee;
  final double headPosition;
  final double bodyTilt;
  final int framesAnalyzed;
  final List<Finding> findings;

  const _BowlingMetrics({
    required this.type,
    required this.trunkLean,
    required this.armArc,
    required this.frontKnee,
    required this.headPosition,
    required this.bodyTilt,
    required this.framesAnalyzed,
    required this.findings,
  });
}


// ── Screen ────────────────────────────────────────────────────────────────────

class BowlingAnalysisScreen extends StatefulWidget {
  const BowlingAnalysisScreen({super.key});

  @override
  State<BowlingAnalysisScreen> createState() => _BowlingAnalysisScreenState();
}

class _BowlingAnalysisScreenState extends State<BowlingAnalysisScreen> with WidgetsBindingObserver {
  BowlingType _bowlingType = BowlingType.fast;
  _Phase _phase = _Phase.typeSelect;

  CameraController? _ctrl;
  bool _camReady = false;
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

  final List<double> _trunkLeans = [];
  final List<double> _armArcs = [];
  final List<double> _frontKnees = [];
  final List<double> _headPositions = [];
  final List<double> _bodyTilts = [];
  // Exploratory bowling-arm elbow-angle estimate — see
  // services/bowling_findings.dart's file header for why this is never an
  // ICC legality determination.
  final List<double> _elbowAngles = [];

  // Motion validation only — a stationary recording (no actual bowling
  // action) still lets ML Kit detect a pose every frame, so frame count
  // alone can't tell "stood still" apart from "bowled". A genuine bowling
  // action swings the arm from down by the side up through release, which
  // _armArcs already tracks (wrist elevation above the shoulder line, in
  // degrees) — reusing it here means no new landmark tracking, no change
  // to the biomechanics calculation itself, and no new per-frame list.
  static const double _kMinArmArcRange = 25.0; // degrees

  bool get _hadSufficientMotion {
    if (_armArcs.length < 15) return false;
    final minArc = _armArcs.reduce(min);
    final maxArc = _armArcs.reduce(max);
    return (maxArc - minArc) >= _kMinArmArcRange;
  }

  _BowlingMetrics? _results;
  late final PoseDetector _poseDetector;
  DateTime? _assessedAt;
  DateTime? _lastAnalysisDate;

  // Backend sync state for the just-completed assessment — see
  // services/motion_lab_sync.dart.
  String? _idempotencyKey;
  bool _uploading = false;
  MotionLabUploadOutcome? _uploadOutcome;
  String? _uploadMessage;
  DateTime? _uploadNextAvailableAt;

  // Results saved on a previous visit that never got confirmed by the
  // server. Checked once per visit; retried only on an explicit tap.
  List<Map<String, dynamic>> _pendingEntries = [];
  bool _retryingAllPending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _poseDetector = PoseDetector(
      options: PoseDetectorOptions(mode: PoseDetectionMode.stream),
    );
    _initCamera();
    _loadLastAnalysis();
    _loadPendingEntries();
  }

  // Step 19C.14 Phase 5 — see running_analysis_screen.dart's identical fix:
  // the OS can tear down the native camera session while backgrounded,
  // leaving _ctrl believing it's still active. An in-progress recording
  // can't be meaningfully resumed after that, so it's stopped and the
  // athlete returns to setup rather than resuming into a dead session.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (_ctrl == null) return;
      if (_isStreaming) {
        _isStreaming = false;
        _ctrl!.stopImageStream().catchError((_) {});
      }
      _ctrl!.dispose();
      _ctrl = null;
      if (mounted && _phase == _Phase.recording) {
        setState(() => _phase = _Phase.setup);
      }
    } else if (state == AppLifecycleState.resumed &&
        _ctrl == null &&
        (_phase == _Phase.typeSelect || _phase == _Phase.setup)) {
      _initCamera();
    }
  }

  Future<void> _loadPendingEntries() async {
    final pending = await LocalLogStore.unsyncedBowlingEntries();
    if (mounted) setState(() => _pendingEntries = pending);
  }

  Future<void> _retryAllPendingEntries() async {
    if (_retryingAllPending || _pendingEntries.isEmpty) return;
    setState(() => _retryingAllPending = true);
    for (final entry in List.of(_pendingEntries)) {
      final key = entry['idempotencyKey'];
      final date = entry['date'];
      final type = entry['type'];
      if (key is! String || date is! String || type is! String) continue;
      final assessedAt = DateTime.tryParse(date);
      if (assessedAt == null) continue;
      try {
        await MotionLabSyncService.uploadBowling(
          idempotencyKey: key,
          assessedAt: assessedAt,
          results: BowlingResults(
            type: type,
            trunkLean: _asDouble(entry['trunkLean']),
            armArc: _asDouble(entry['armArc']),
            frontKnee: _asDouble(entry['frontKnee']),
            headPosition: _asDouble(entry['headPosition']),
            bodyTilt: _asDouble(entry['bodyTilt']),
          ),
        );
      } catch (_) {
        // Best-effort — still-pending entries are reflected by the reload.
      }
    }
    await _loadPendingEntries();
    if (mounted) setState(() => _retryingAllPending = false);
  }

  static double _asDouble(dynamic v) => v is num ? v.toDouble() : 0.0;

  /// Real "recent analysis" indicator — the most recent saved entry's date,
  /// nothing invented.
  Future<void> _loadLastAnalysis() async {
    final history = await LocalLogStore.bowlingHistory();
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

  Future<void> _initCamera() async {
    if (!await LocalLogStore.cameraConsent()) {
      if (mounted) {
        setState(() {
          _cameraError = "Camera-based features are off.\nEnable them in Privacy & Security settings.";
          _permissionDenied = false;
        });
      }
      return;
    }
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) setState(() => _cameraError = "No camera found on this device");
        return;
      }
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      _ctrl = CameraController(
        back,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup:
            Platform.isAndroid ? ImageFormatGroup.nv21 : ImageFormatGroup.bgra8888,
      );
      await _ctrl!.initialize();
      _minZoom = await _ctrl!.getMinZoomLevel();
      _maxZoom = await _ctrl!.getMaxZoomLevel();
      if (mounted) setState(() { _camReady = true; _cameraError = null; _permissionDenied = false; });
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
    await _initCamera();
  }

  Future<void> _switchCamera() async {
    if (_ctrl == null) return;
    final cameras = await availableCameras();
    if (cameras.length < 2) return;
    final currentDir = _ctrl!.description.lensDirection;
    final next = cameras.firstWhere(
      (c) => c.lensDirection != currentDir,
      orElse: () => cameras.first,
    );
    await _ctrl!.dispose();
    _ctrl = CameraController(
      next,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup:
          Platform.isAndroid ? ImageFormatGroup.nv21 : ImageFormatGroup.bgra8888,
    );
    await _ctrl!.initialize();
    _minZoom = await _ctrl!.getMinZoomLevel();
    _maxZoom = await _ctrl!.getMaxZoomLevel();
    if (mounted) setState(() { _camReady = true; _currentZoom = 1.0; });
  }

  Future<void> _setZoom(double zoom) async {
    if (_ctrl == null || !_ctrl!.value.isInitialized) return;
    final clamped = zoom.clamp(_minZoom, _maxZoom);
    await _ctrl!.setZoomLevel(clamped);
    if (mounted) setState(() => _currentZoom = clamped);
  }

  Future<void> _toggleFlash() async {
    if (_ctrl == null) return;
    final next = _isFlashOn ? FlashMode.off : FlashMode.torch;
    await _ctrl!.setFlashMode(next);
    if (mounted) setState(() => _isFlashOn = !_isFlashOn);
  }

  Future<void> _onTapFocus(TapDownDetails details, BoxConstraints box) async {
    if (_ctrl == null || !_ctrl!.value.isInitialized) return;
    final x = (details.localPosition.dx / box.maxWidth).clamp(0.0, 1.0);
    final y = (details.localPosition.dy / box.maxHeight).clamp(0.0, 1.0);
    try {
      await _ctrl!.setFocusPoint(Offset(x, y));
      await _ctrl!.setExposurePoint(Offset(x, y));
      if (!mounted) return;
      setState(() => _focusPoint = details.localPosition);
      await Future.delayed(const Duration(seconds: 2));
      if (mounted) setState(() => _focusPoint = null);
    } catch (_) {}
  }

  void _selectType(BowlingType type) {
    setState(() {
      _bowlingType = type;
      _phase = _Phase.setup;
    });
  }

  Future<void> _startRecording() async {
    if (_ctrl == null || !_ctrl!.value.isInitialized) return;
    _trunkLeans.clear();
    _armArcs.clear();
    _frontKnees.clear();
    _headPositions.clear();
    _bodyTilts.clear();
    setState(() {
      _phase = _Phase.recording;
      _frameCount = 0;
    });
    // Analyse the live camera stream (~30fps) so the delivery instant is
    // actually captured — takePicture polling was far too slow for this.
    await _ctrl!.startImageStream(_processCameraImage);
    _isStreaming = true;
  }

  Future<void> _stopRecording() async {
    if (_isStreaming) {
      _isStreaming = false;
      try {
        await _ctrl!.stopImageStream();
      } catch (_) {}
    }
    setState(() => _phase = _Phase.processing);
    await Future.delayed(const Duration(milliseconds: 300));
    _computeResults();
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
    final ctrl = _ctrl;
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

  static double _angle3(
      double ax, double ay, double bx, double by, double cx, double cy) {
    final v1x = ax - bx, v1y = ay - by;
    final v2x = cx - bx, v2y = cy - by;
    final dot = v1x * v2x + v1y * v2y;
    final m1 = sqrt(v1x * v1x + v1y * v1y);
    final m2 = sqrt(v2x * v2x + v2y * v2y);
    if (m1 == 0 || m2 == 0) return 90;
    return acos((dot / (m1 * m2)).clamp(-1.0, 1.0)) * 180 / pi;
  }

  void _extractMetrics(Pose pose) {
    final lm = pose.landmarks;
    PoseLandmark? p(PoseLandmarkType t) => lm[t];

    final ls = p(PoseLandmarkType.leftShoulder);
    final rs = p(PoseLandmarkType.rightShoulder);
    final lh = p(PoseLandmarkType.leftHip);
    final rh = p(PoseLandmarkType.rightHip);
    final lKnee = p(PoseLandmarkType.leftKnee);
    final rKnee = p(PoseLandmarkType.rightKnee);
    final lAnkle = p(PoseLandmarkType.leftAnkle);
    final rAnkle = p(PoseLandmarkType.rightAnkle);
    final lWrist = p(PoseLandmarkType.leftWrist);
    final rWrist = p(PoseLandmarkType.rightWrist);
    final lElbow = p(PoseLandmarkType.leftElbow);
    final rElbow = p(PoseLandmarkType.rightElbow);
    final lEar = p(PoseLandmarkType.leftEar);
    final rEar = p(PoseLandmarkType.rightEar);

    if (ls == null || rs == null || lh == null || rh == null) return;

    final msx = (ls.x + rs.x) / 2, msy = (ls.y + rs.y) / 2;
    final mhx = (lh.x + rh.x) / 2, mhy = (lh.y + rh.y) / 2;

    // 1. Trunk lean — shoulder-hip line from vertical
    final dy = mhy - msy;
    final dx = (msx - mhx).abs();
    if (dy > 10) _trunkLeans.add(atan2(dx, dy) * 180 / pi);

    // 2. Arm arc — wrist elevation above shoulder line (converted to degrees)
    if (lWrist != null && rWrist != null) {
      final highWristY = min(lWrist.y, rWrist.y);
      final shoulderY = min(ls.y, rs.y);
      final trunkH = (mhy - msy).abs().clamp(1.0, double.infinity);
      final arcRatio = (shoulderY - highWristY) / trunkH;
      _armArcs.add((arcRatio * 90).clamp(-20.0, 90.0));
    }

    // 2b. Bowling-arm elbow angle — exploratory estimate only (see
    // services/bowling_findings.dart). Kept in sync with 2's "higher wrist"
    // side selection so both describe the same arm each frame.
    final elbow = elbowAngleForFrame(
      lShoulderX: ls.x, lShoulderY: ls.y, rShoulderX: rs.x, rShoulderY: rs.y,
      lElbowX: lElbow?.x, lElbowY: lElbow?.y, rElbowX: rElbow?.x, rElbowY: rElbow?.y,
      lWristX: lWrist?.x, lWristY: lWrist?.y, rWristX: rWrist?.x, rWristY: rWrist?.y,
    );
    if (elbow != null) _elbowAngles.add(elbow);

    // 3. Front knee angle — the lower (planted) leg at delivery
    if (lKnee != null && rKnee != null && lAnkle != null && rAnkle != null) {
      final useLef = lKnee.y > rKnee.y;
      final fHip = useLef ? lh : rh;
      final fKnee = useLef ? lKnee : rKnee;
      final fAnkle = useLef ? lAnkle : rAnkle;
      _frontKnees.add(
          _angle3(fHip.x, fHip.y, fKnee.x, fKnee.y, fAnkle.x, fAnkle.y));
    }

    // 4. Head position — ear offset from shoulder vertical
    if (lEar != null && rEar != null) {
      final earX = (lEar.x + rEar.x) / 2;
      final earY = (lEar.y + rEar.y) / 2;
      final ddx = (earX - msx).abs();
      final ddy = (msy - earY).abs().clamp(5.0, double.infinity);
      _headPositions.add(atan2(ddx, ddy) * 180 / pi);
    }

    // 5. Shoulder tilt — lateral lean
    final sx = (rs.x - ls.x).abs().clamp(1.0, double.infinity);
    final sy = (ls.y - rs.y).abs();
    _bodyTilts.add(atan2(sy, sx) * 180 / pi);
  }

  double _avg(List<double> l) =>
      l.isEmpty ? 0 : l.reduce((a, b) => a + b) / l.length;

  void _computeResults() {
    if (_frameCount == 0) {
      setState(() => _phase = _Phase.setup);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                "No pose detected. Try better lighting and full body in frame.")),
      );
      return;
    }
    if (!_hadSufficientMotion) {
      // Never saved, never uploaded, never touches the cooldown — exactly
      // like a complete bowling attempt is required before the gate below
      // is ever reached.
      setState(() => _phase = _Phase.insufficientMotion);
      return;
    }
    final type = _bowlingType == BowlingType.fast ? 'fast' : 'spin';
    final findings = computeBowlingFindings(
      bowlingTypeLabel: type,
      trunkLeans: _trunkLeans,
      armArcs: _armArcs,
      frontKnees: _frontKnees,
      headPositions: _headPositions,
      bodyTilts: _bodyTilts,
      elbowAngles: _elbowAngles,
    );
    _results = _BowlingMetrics(
      type: _bowlingType,
      trunkLean: _avg(_trunkLeans),
      armArc: _avg(_armArcs),
      frontKnee: _avg(_frontKnees),
      headPosition: _avg(_headPositions),
      bodyTilt: _avg(_bodyTilts),
      framesAnalyzed: _frameCount,
      findings: findings,
    );
    // Captured once so the on-screen summary and the saved history entry
    // always agree on exactly when this assessment happened.
    final now = DateTime.now();
    _assessedAt = now;

    // Generated and persisted BEFORE any network attempt, so a retry always
    // reuses this exact key rather than minting a new one.
    final idempotencyKey = MotionLabSyncService.newIdempotencyKey();
    _idempotencyKey = idempotencyKey;

    unawaited(LocalLogStore.addBowlingEntry({
      'date': now.toIso8601String(),
      'type': type,
      'trunkLean': _results!.trunkLean,
      'armArc': _results!.armArc,
      'frontKnee': _results!.frontKnee,
      'headPosition': _results!.headPosition,
      'bodyTilt': _results!.bodyTilt,
      'idempotencyKey': idempotencyKey,
      'syncStatus': 'pending',
      'algorithmVersion': kBowlingAlgorithmVersion,
      'thresholdVersion': kBowlingThresholdVersion,
      'findings': findings.map((f) => f.toJson()).toList(),
    }).then((_) => _uploadToServer(
          idempotencyKey: idempotencyKey,
          assessedAt: now,
          type: type,
          trunkLean: _results!.trunkLean,
          armArc: _results!.armArc,
          frontKnee: _results!.frontKnee,
          headPosition: _results!.headPosition,
          bodyTilt: _results!.bodyTilt,
          findings: findings,
        )));
    setState(() => _phase = _Phase.results);
  }

  /// Uploads this one completed assessment, reusing [idempotencyKey]
  /// exactly as generated at save time. Never throws.
  Future<void> _uploadToServer({
    required String idempotencyKey,
    required DateTime assessedAt,
    required String type,
    required double trunkLean,
    required double armArc,
    required double frontKnee,
    required double headPosition,
    required double bodyTilt,
    required List<Finding> findings,
  }) async {
    if (mounted) setState(() => _uploading = true);
    final result = await MotionLabSyncService.uploadBowling(
      idempotencyKey: idempotencyKey,
      assessedAt: assessedAt,
      results: BowlingResults(
        type: type,
        trunkLean: trunkLean,
        armArc: armArc,
        frontKnee: frontKnee,
        headPosition: headPosition,
        bodyTilt: bodyTilt,
        findings: findings,
      ),
      algorithmVersion: kBowlingAlgorithmVersion,
      thresholdVersion: kBowlingThresholdVersion,
      captureQuality: {
        'framesAnalyzed': _frameCount,
        'armArcRangeDeg': _armArcs.isEmpty ? null : (_armArcs.reduce(max) - _armArcs.reduce(min)),
        'bowlingType': type,
      },
    );
    if (!mounted) return;
    setState(() {
      _uploading = false;
      _uploadOutcome = result.outcome;
      _uploadMessage = result.message;
      _uploadNextAvailableAt = result.nextAvailableAt;
    });
  }

  /// Manual retry only — never called automatically.
  Future<void> _retryUpload() async {
    final key = _idempotencyKey;
    final r = _results;
    final at = _assessedAt;
    if (key == null || r == null || at == null || _uploading) return;
    await _uploadToServer(
      idempotencyKey: key,
      assessedAt: at,
      type: r.type == BowlingType.fast ? 'fast' : 'spin',
      trunkLean: r.trunkLean,
      armArc: r.armArc,
      frontKnee: r.frontKnee,
      headPosition: r.headPosition,
      bodyTilt: r.bodyTilt,
      findings: r.findings,
    );
  }

  @override
  void dispose() {
    if (_isStreaming) {
      _isStreaming = false;
      _ctrl?.stopImageStream().catchError((_) {});
    }
    _ctrl?.dispose();
    _poseDetector.close();
    super.dispose();
  }

  // ── BUILD ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) => FeatureGuard(
      feature: FeatureKeys.bowling, child: _gatedBody(context));

  Widget _gatedBody(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: const Text("Bowling analysis"),
      ),
      body: switch (_phase) {
        _Phase.typeSelect => _buildTypeSelect(),
        _Phase.setup => _buildSetup(),
        _Phase.recording => _buildRecording(),
        _Phase.processing => _buildProcessing(),
        _Phase.results => _buildResults(),
        _Phase.insufficientMotion => _buildInsufficientMotionPhase(),
      },
    );
  }

  Widget _buildInsufficientMotionPhase() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.sports_cricket_rounded, size: 40, color: kTextMuted),
            const SizedBox(height: 16),
            const Text(
              "Not enough bowling action detected",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.2),
            ),
            const SizedBox(height: 6),
            const Text(
              "This recording didn't show enough arm motion to analyse a delivery. Make sure you bowl a full delivery, from run-up through release, for the whole recording, then try again.",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () {
                hapticConfirm();
                setState(() => _phase = _Phase.setup);
              },
              child: const Text('Try Again'),
            ),
          ],
        ),
      ),
    );
  }

  // ── Type Select ───────────────────────────────────────────────────────────

  Widget _buildTypeSelect() {
    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 24),
      children: [
        Semantics(
          header: true,
          child: const Text(
            "Select bowling type",
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.4),
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          "Choose the type of bowling to analyse",
          style: TextStyle(fontSize: 15, color: kTextSecondary, height: 1.4),
        ),
        const SizedBox(height: 24),
        _TypeCard(
          title: "Fast bowling",
          subtitle: "Pace, seam & swing bowlers",
          icon: Icons.flash_on_rounded,
          accentColor: kWarn,
          metrics: const [
            "Trunk lean",
            "Arm arc",
            "Front knee",
            "Head position",
            "Shoulder tilt"
          ],
          onTap: () => _selectType(BowlingType.fast),
        ),
        const SizedBox(height: 12),
        _TypeCard(
          title: "Spin bowling",
          subtitle: "Off-spin, leg-spin & left-arm spin",
          icon: Icons.rotate_right_rounded,
          accentColor: kViolet,
          metrics: const [
            "Body rotation",
            "Arm arc",
            "Pivot angle",
            "Head position",
            "Release tilt"
          ],
          onTap: () => _selectType(BowlingType.spin),
        ),
        if (_lastAnalysisDate != null) ...[
          const SizedBox(height: 16),
          Row(children: [
            const Icon(Icons.history_rounded, size: 15, color: kTextSecondary),
            const SizedBox(width: 6),
            Text('Last analyzed ${_fmtRelativeDate(_lastAnalysisDate!)}',
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: kTextSecondary)),
          ]),
        ],
        if (_pendingEntries.isNotEmpty) ...[
          const SizedBox(height: 16),
          _buildPendingSyncBanner(),
        ],
      ],
    );
  }

  /// Minimal status row for results saved on this device but never
  /// confirmed by the server — same visual language used across Posture
  /// and Running's equivalent rows.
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

  // ── Setup ─────────────────────────────────────────────────────────────────

  Widget _buildSetup() {
    if (_cameraError != null) {
      return CameraErrorView(
        message: _cameraError!,
        showSettingsButton: _permissionDenied,
        onRetry: _retryCamera,
      );
    }
    final isFast = _bowlingType == BowlingType.fast;

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 24),
      children: [
        Semantics(
          header: true,
          child: Text(
            isFast ? "Fast bowling analysis" : "Spin bowling analysis",
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.4),
          ),
        ),
        const SizedBox(height: 20),
        const _InfoCard(
          icon: Icons.videocam_outlined,
          title: "Camera setup",
          items: [
            "Place phone on a stable surface at hip height",
            "Film from the side — perpendicular to run-up",
            "Full body must be visible in frame",
            "Good, even lighting is essential",
          ],
        ),
        const SizedBox(height: 12),
        _InfoCard(
          icon: isFast ? Icons.flash_on_rounded : Icons.rotate_right_rounded,
          title: isFast ? "Fast bowling tips" : "Spin bowling tips",
          items: isFast
              ? const [
                  "Bowl at full pace — natural action",
                  "Complete full delivery + follow-through",
                  "Record 3–5 deliveries for best accuracy",
                  "Wear fitted clothing for better detection",
                ]
              : const [
                  "Bowl with full spinning action",
                  "Include complete pivot & follow-through",
                  "Record 3–5 deliveries for best accuracy",
                  "Wear fitted clothing for better detection",
                ],
        ),
        const SizedBox(height: 12),
        _InfoCard(
          icon: Icons.analytics_outlined,
          title: "What we analyse",
          items: isFast
              ? const [
                  "Trunk lean at delivery stride",
                  "Bowling arm arc & elevation",
                  "Front knee angle — braced vs collapsed",
                  "Head position & alignment",
                  "Shoulder line tilt (side-on vs front-on)",
                ]
              : const [
                  "Body rotation at delivery",
                  "Bowling arm arc & elevation",
                  "Pivot angle & hip drive",
                  "Head position & alignment",
                  "Lateral tilt at release",
                ],
        ),
        const SizedBox(height: 28),
        ElevatedButton.icon(
          onPressed: _camReady
              ? () {
                  hapticConfirm();
                  _startRecording();
                }
              : null,
          icon: const Icon(Icons.fiber_manual_record_rounded, size: 18),
          label: const Text("Start recording"),
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: () {
            hapticSelect();
            setState(() => _phase = _Phase.typeSelect);
          },
          style: TextButton.styleFrom(foregroundColor: kTextSecondary),
          icon: const Icon(Icons.arrow_back_rounded, size: 18),
          label: const Text("Change bowling type"),
        ),
      ],
    );
  }

  // ── Recording ─────────────────────────────────────────────────────────────

  Widget _buildRecording() {
    if (!_camReady) return const Center(child: CircularProgressIndicator());
    final isFast = _bowlingType == BowlingType.fast;
    final typeColor = isFast ? kWarn : kViolet;

    return LayoutBuilder(builder: (context, constraints) {
      return GestureDetector(
        onScaleStart: (_) => _baseZoom = _currentZoom,
        onScaleUpdate: (d) => _setZoom(_baseZoom * d.scale),
        onTapDown: (d) => _onTapFocus(d, constraints),
        child: Stack(
          fit: StackFit.expand,
          children: [
            FullBleedCameraPreview(
              controller: _ctrl!,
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

            // ── Top bar ─────────────────────────────────────────────
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _CamIconButton(
                        icon: Icons.flip_camera_ios_rounded,
                        onTap: _switchCamera,
                      ),
                      // Mode + frame count pill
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
                                color: typeColor, size: 10),
                            const SizedBox(width: 5),
                            Text(
                              "${isFast ? 'FAST' : 'SPIN'}  •  $_frameCount fr",
                              style: TextStyle(
                                  color: typeColor,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold),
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

            // ── Right-side zoom controls ──────────────────────────────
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
                          border:
                              Border.all(color: kOnCamera, width: 3),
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
                    const Text("Stop & Analyse",
                        style: TextStyle(
                            color: kOnCameraSoft, fontSize: 12)),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    });
  }

  // ── Processing ────────────────────────────────────────────────────────────

  Widget _buildProcessing() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CircularProgressIndicator(strokeWidth: 2, color: kAccent),
          const SizedBox(height: 16),
          Text(
            "Analysing ${_bowlingType == BowlingType.fast ? 'fast' : 'spin'} bowling action...",
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: kTextPrimary),
          ),
          const SizedBox(height: 6),
          Text(
            "$_frameCount frames captured",
            style: const TextStyle(fontSize: 14, color: kTextSecondary),
          ),
        ],
      ),
    );
  }

  // ── Results ───────────────────────────────────────────────────────────────

  Widget _buildResults() {
    final m = _results!;
    final isFast = m.type == BowlingType.fast;
    final findings = m.findings;
    final measuredCount = findings.where((f) => f.value != null).length;
    final reviewCount = findings
        .where((f) =>
            f.interpretationState == FindingInterpretation.possibleDeviation ||
            f.interpretationState == FindingInterpretation.reviewSuggested)
        .length;
    final unavailableCount =
        findings.where((f) => f.interpretationState == FindingInterpretation.unavailable).length;

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 24),
      children: [
        // Header
        Semantics(
          header: true,
          child: Text(
            isFast ? "Fast bowling analysis" : "Spin bowling analysis",
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.4),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          "${m.framesAnalyzed} frames analysed"
          "${_assessedAt == null ? '' : ' · ${_fmtAssessedDate(_assessedAt!)}'}",
          style: const TextStyle(fontSize: 13, color: kTextSecondary),
        ),
        const SizedBox(height: 8),
        // Assessment summary — measurement counts only. No single artificial
        // overall score: each finding carries its own evidence-based
        // interpretation state (see services/bowling_findings.dart).
        Wrap(spacing: 14, runSpacing: 6, children: [
          _summaryTally(kTextSecondary, measuredCount, 'measured'),
          if (reviewCount > 0) _summaryTally(kWarn, reviewCount, 'worth a look'),
          if (unavailableCount > 0) _summaryTally(kTextMuted, unavailableCount, 'not measurable'),
        ]),
        const SizedBox(height: 6),
        _buildSyncStatusRow(),
        const SizedBox(height: 14),

        for (final f in findings) _findingCard(f),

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
              Icon(Icons.sports_cricket_rounded, color: kTextSecondary, size: 20),
              SizedBox(width: 12),
              Expanded(
                child: Text(
                  'This is a 2D screening estimate from a single smartphone camera — not a '
                  'clinical, performance, or ICC legality assessment. Discuss these '
                  'observations with your bowling coach.',
                  style: TextStyle(fontSize: 13, color: kTextSecondary, height: 1.4),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () {
                  hapticSelect();
                  setState(() => _phase = _Phase.typeSelect);
                },
                icon: const Icon(Icons.swap_horiz_rounded, size: 20),
                label: const Text("Change type"),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: () {
                  hapticConfirm();
                  setState(() {
                    _phase = _Phase.setup;
                    _results = null;
                  });
                },
                icon: const Icon(Icons.refresh_rounded, size: 20),
                label: const Text("Analyse again"),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── Finding cards ────────────────────────────────────────────────────────
  // PART 4's 5-state interpretation system, replacing the old fixed
  // good/watch/flagged thresholds (which, for front-knee angle and low arm
  // elevation, asserted "high injury risk" with no citable source — removed;
  // see services/bowling_findings.dart for the sourced replacement).

  static Color _interpretationColor(FindingInterpretation s) => switch (s) {
        FindingInterpretation.withinReference => kSuccess,
        FindingInterpretation.possibleDeviation => kWarn,
        FindingInterpretation.reviewSuggested => kDanger,
        FindingInterpretation.inconclusive => kTextMuted,
        FindingInterpretation.unavailable => kTextMuted,
      };

  static String _interpretationLabel(FindingInterpretation s) => switch (s) {
        FindingInterpretation.withinReference => 'Within reference range',
        FindingInterpretation.possibleDeviation => 'Possible deviation detected',
        FindingInterpretation.reviewSuggested => 'Review suggested',
        FindingInterpretation.inconclusive => 'Inconclusive',
        FindingInterpretation.unavailable => 'Measurement unavailable',
      };

  Widget _findingCard(Finding f) {
    final color = _interpretationColor(f.interpretationState);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(kRadius),
        border: Border.all(color: kBorder, width: 0.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          title: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(f.label,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary)),
                    const SizedBox(height: 4),
                    Row(children: [
                      Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(_interpretationLabel(f.interpretationState),
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: kTextSecondary)),
                      ),
                    ]),
                  ],
                ),
              ),
              if (f.value != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 2),
                  child: Text('${f.value!.toStringAsFixed(1)}${f.unit.isEmpty ? '' : ' ${f.unit}'}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.3)),
                ),
            ],
          ),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(f.interpretationText,
                  style: const TextStyle(fontSize: 13.5, color: kTextSecondary, height: 1.4)),
            ),
            const SizedBox(height: 10),
            if (f.formula.isNotEmpty) _technicalRow('Formula', f.formula),
            if (f.landmarksUsed.isNotEmpty) _technicalRow('Landmarks', f.landmarksUsed.join(', ')),
            if (f.referenceSource.isNotEmpty) _technicalRow('Reference', f.referenceSource),
            if (f.limitations.isNotEmpty) _technicalRow('Limitations', f.limitations),
            _technicalRow('Confidence', f.confidence.name),
          ],
        ),
      ),
    );
  }

  Widget _technicalRow(String label, String value) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label.toUpperCase(),
                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: kTextMuted, letterSpacing: 0.4)),
            const SizedBox(height: 2),
            Text(value, style: const TextStyle(fontSize: 12.5, color: kTextSecondary, height: 1.35)),
          ],
        ),
      );

  /// The one status row this screen adds for backend sync — same visual
  /// language as Posture/Running's equivalent rows.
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

// ── Type Card ─────────────────────────────────────────────────────────────────

class _TypeCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accentColor;
  final List<String> metrics;
  final VoidCallback onTap;

  const _TypeCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accentColor,
    required this.metrics,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '$title. $subtitle.',
      child: Material(
        color: kCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(kRadius),
          side: const BorderSide(color: kBorder, width: 0.6),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            hapticSelect();
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 12, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(icon, color: accentColor, size: 22),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: kTextPrimary,
                              letterSpacing: -0.2)),
                      const SizedBox(height: 2),
                      Text(subtitle,
                          style: const TextStyle(
                              fontSize: 14, color: kTextSecondary)),
                      const SizedBox(height: 8),
                      Text(
                        metrics.join('  ·  '),
                        style: const TextStyle(
                            fontSize: 13, color: kTextMuted, height: 1.4),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(Icons.chevron_right_rounded,
                      size: 20, color: kTextMuted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Info Card ─────────────────────────────────────────────────────────────────

class _InfoCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final List<String> items;

  const _InfoCard({
    required this.icon,
    required this.title,
    required this.items,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(kRadius),
        border: Border.all(color: kBorder, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: kTextSecondary, size: 20),
              const SizedBox(width: 10),
              Text(title,
                  style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: kTextPrimary)),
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
                        decoration: const BoxDecoration(
                            color: kTextMuted, shape: BoxShape.circle),
                      ),
                    ),
                    Expanded(
                      child: Text(item,
                          style: const TextStyle(
                              fontSize: 14,
                              color: kTextSecondary,
                              height: 1.4)),
                    ),
                  ],
                ),
              )),
        ],
      ),
    );
  }
}

// -- Shared camera control widgets ---------------------------------------------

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
        child: Icon(icon, size: 22,
            color: active ? kOnAccent : kTextPrimary),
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
            "${zoom.toStringAsFixed(1)}x",
            style: TextStyle(
                color: kTextPrimary, fontSize: 11, fontWeight: FontWeight.bold),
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
