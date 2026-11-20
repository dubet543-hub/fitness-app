import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'services/local_log_store.dart';
import 'services/motion_lab_sync.dart';
import 'models/motion_lab_models.dart';
import 'core/theme.dart';
import 'widgets/common_widgets.dart';
import 'services/entitlements.dart';
import 'widgets/feature_gate.dart';

// ── Enums ─────────────────────────────────────────────────────────────────────

enum BowlingType { fast, spin }

enum _Phase { typeSelect, setup, recording, processing, results }

// ── Data ──────────────────────────────────────────────────────────────────────

class _BowlingMetrics {
  final BowlingType type;
  final double trunkLean;
  final double armArc;
  final double frontKnee;
  final double headPosition;
  final double bodyTilt;
  final int framesAnalyzed;

  const _BowlingMetrics({
    required this.type,
    required this.trunkLean,
    required this.armArc,
    required this.frontKnee,
    required this.headPosition,
    required this.bodyTilt,
    required this.framesAnalyzed,
  });
}

class _Info {
  final Color color;
  final String label;
  final String tip;
  const _Info(this.color, this.label, this.tip);
}

class _OverallInfo {
  final Color color;
  final String label;
  const _OverallInfo(this.color, this.label);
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
        if (mounted) setState(() => _frameCount++);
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
    _results = _BowlingMetrics(
      type: _bowlingType,
      trunkLean: _avg(_trunkLeans),
      armArc: _avg(_armArcs),
      frontKnee: _avg(_frontKnees),
      headPosition: _avg(_headPositions),
      bodyTilt: _avg(_bodyTilts),
      framesAnalyzed: _frameCount,
    );
    // Captured once so the on-screen summary and the saved history entry
    // always agree on exactly when this assessment happened.
    final now = DateTime.now();
    _assessedAt = now;
    final type = _bowlingType == BowlingType.fast ? 'fast' : 'spin';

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
    }).then((_) => _uploadToServer(
          idempotencyKey: idempotencyKey,
          assessedAt: now,
          type: type,
          trunkLean: _results!.trunkLean,
          armArc: _results!.armArc,
          frontKnee: _results!.frontKnee,
          headPosition: _results!.headPosition,
          bodyTilt: _results!.bodyTilt,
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
      ),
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
      },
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

  /// Same _Info calls _fastCards/_spinCards already make per card — reused
  /// here only to tally colours for the summary, not to add any new
  /// judgement beyond what each card already independently computes.
  List<_Info> _infosFor(_BowlingMetrics m) => m.type == BowlingType.fast
      ? [
          _trunkFast(m.trunkLean),
          _armFast(m.armArc),
          _kneeFast(m.frontKnee),
          _headInfo(m.headPosition),
          _tiltFast(m.bodyTilt),
        ]
      : [
          _trunkSpin(m.trunkLean),
          _armSpin(m.armArc),
          _kneeSpin(m.frontKnee),
          _headInfo(m.headPosition),
          _tiltSpin(m.bodyTilt),
        ];

  Widget _buildResults() {
    final m = _results!;
    final isFast = m.type == BowlingType.fast;
    final overall = _overallFeedback(m);
    final cards = isFast ? _fastCards(m) : _spinCards(m);
    final infos = _infosFor(m);
    final goodCount = infos.where((i) => i.color == kSuccess).length;
    final watchCount = infos.where((i) => i.color == kWarn).length;
    final flaggedCount = infos.where((i) => i.color == kDanger).length;

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 24),
      children: [
        // Header
        Semantics(
          header: true,
          child: Text(
            isFast ? "Fast bowling results" : "Spin bowling results",
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.4),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: overall.color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                overall.label,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: kTextPrimary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          "${m.framesAnalyzed} frames analysed"
          "${_assessedAt == null ? '' : ' · ${_fmtAssessedDate(_assessedAt!)}'}",
          style: const TextStyle(fontSize: 13, color: kTextSecondary),
        ),
        if (goodCount + watchCount + flaggedCount > 0) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 14, runSpacing: 6, children: [
            if (goodCount > 0) _summaryTally(kSuccess, goodCount, 'good'),
            if (watchCount > 0) _summaryTally(kWarn, watchCount, 'to watch'),
            if (flaggedCount > 0) _summaryTally(kDanger, flaggedCount, 'flagged'),
          ]),
        ],
        const SizedBox(height: 6),
        _buildSyncStatusRow(),
        const SizedBox(height: 14),

        // Metric rows
        Container(
          decoration: BoxDecoration(
            color: kCard,
            borderRadius: BorderRadius.circular(kRadius),
            border: Border.all(color: kBorder, width: 0.6),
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
              Icon(Icons.sports_cricket_rounded, color: kTextSecondary, size: 20),
              SizedBox(width: 12),
              Expanded(
                child: Text(
                  'This analysis flags difficulties in your bowling action only. Consult your Bowling Coach to address them.',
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

  // ── Metric card builders ──────────────────────────────────────────────────

  List<Widget> _fastCards(_BowlingMetrics m) => [
        _card(
          title: "Trunk lean",
          value: "${m.trunkLean.toStringAsFixed(1)}°",
          ideal: "Ideal: 15–25°",
          info: _trunkFast(m.trunkLean),
        ),
        _card(
          title: "Bowling arm arc",
          value: _arcLabel(m.armArc),
          ideal: "Ideal: high arm action (> 45°)",
          info: _armFast(m.armArc),
        ),
        _card(
          title: "Front knee angle",
          value: "${m.frontKnee.toStringAsFixed(1)}°",
          ideal: "Ideal: 150–175° (braced leg)",
          info: _kneeFast(m.frontKnee),
        ),
        _card(
          title: "Head position",
          value: "${m.headPosition.toStringAsFixed(1)}°",
          ideal: "Ideal: < 8° forward tilt",
          info: _headInfo(m.headPosition),
        ),
        _card(
          title: "Shoulder tilt",
          value: "${m.bodyTilt.toStringAsFixed(1)}°",
          ideal: "Ideal: 10–25° (side-on action)",
          info: _tiltFast(m.bodyTilt),
        ),
      ];

  List<Widget> _spinCards(_BowlingMetrics m) => [
        _card(
          title: "Body rotation",
          value: "${m.trunkLean.toStringAsFixed(1)}°",
          ideal: "Ideal: 10–20° at delivery",
          info: _trunkSpin(m.trunkLean),
        ),
        _card(
          title: "Bowling arm arc",
          value: _arcLabel(m.armArc),
          ideal: "Ideal: full arc over shoulder",
          info: _armSpin(m.armArc),
        ),
        _card(
          title: "Pivot / hip drive",
          value: "${m.frontKnee.toStringAsFixed(1)}°",
          ideal: "Ideal: > 140° pivot",
          info: _kneeSpin(m.frontKnee),
        ),
        _card(
          title: "Head position",
          value: "${m.headPosition.toStringAsFixed(1)}°",
          ideal: "Ideal: < 8° forward tilt",
          info: _headInfo(m.headPosition),
        ),
        _card(
          title: "Release tilt",
          value: "${m.bodyTilt.toStringAsFixed(1)}°",
          ideal: "Ideal: 5–15° lateral tilt",
          info: _tiltSpin(m.bodyTilt),
        ),
      ];

  Widget _card({
    required String title,
    required String value,
    required String ideal,
    required _Info info,
  }) {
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
                    Text(title,
                        style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: kTextPrimary)),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                              color: info.color, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(info.label,
                              style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: kTextSecondary)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(value,
                  style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: kTextPrimary,
                      letterSpacing: -0.4)),
            ],
          ),
          const SizedBox(height: 8),
          Text(info.tip,
              style: const TextStyle(
                  fontSize: 14, color: kTextSecondary, height: 1.4)),
          const SizedBox(height: 4),
          Text(ideal,
              style: const TextStyle(fontSize: 13, color: kTextMuted)),
        ],
      ),
    );
  }

  // ── Status helpers ────────────────────────────────────────────────────────

  _Info _trunkFast(double v) {
    if (v < 10) return _Info(kWarn, "Too upright", "Increase forward lean for power");
    if (v <= 25) return _Info(kSuccess, "Optimal", "Good delivery stride lean");
    return _Info(kDanger, "Excessive lean", "Reduce lean — lower back stress risk");
  }

  _Info _trunkSpin(double v) {
    if (v < 5) return _Info(kWarn, "Upright", "Add body drive for more revolutions");
    if (v <= 20) return _Info(kSuccess, "Good rotation", "Well-balanced body drive");
    return _Info(kWarn, "Over-rotated", "Control body tilt through delivery");
  }

  _Info _armFast(double v) {
    if (v >= 45) return _Info(kSuccess, "High action", "Excellent arm arc — over the top");
    if (v >= 15) return _Info(kWarn, "Medium action", "Work on higher arm position");
    return _Info(kDanger, "Low / Round-arm", "High injury risk — raise the arm");
  }

  _Info _armSpin(double v) {
    if (v >= 30) return _Info(kSuccess, "Full arc", "Good arm over the shoulder");
    if (v >= 10) return _Info(kWarn, "Partial arc", "Extend arm higher for more revs");
    return _Info(kDanger, "Flat arc", "Improve arm elevation for flight & spin");
  }

  _Info _kneeFast(double v) {
    if (v >= 150) return _Info(kSuccess, "Braced", "Strong front leg brace — good power transfer");
    if (v >= 130) return _Info(kWarn, "Soft knee", "Work on bracing the front leg at delivery");
    return _Info(kDanger, "Collapsed", "Front knee buckling — high injury risk");
  }

  _Info _kneeSpin(double v) {
    if (v >= 140) return _Info(kSuccess, "Good pivot", "Strong hip drive through delivery");
    if (v >= 110) return _Info(kWarn, "Partial pivot", "Improve pivot follow-through");
    return _Info(kDanger, "Restricted", "Work on hip flexibility & rotation");
  }

  _Info _headInfo(double v) {
    if (v < 5) return _Info(kSuccess, "Neutral", "Good head & cervical alignment");
    if (v <= 10) return _Info(kWarn, "Slight forward", "Keep chin slightly tucked");
    return _Info(kDanger, "Forward head", "Focus on neutral cervical alignment");
  }

  _Info _tiltFast(double v) {
    if (v >= 10 && v <= 25) return _Info(kSuccess, "Side-on", "Effective side-on delivery action");
    if (v >= 5) return _Info(kWarn, "Moderate", "More side-on action recommended");
    return _Info(kWarn, "Front-on", "Mixed/front-on action — review chest position");
  }

  _Info _tiltSpin(double v) {
    if (v >= 5 && v <= 15) return _Info(kSuccess, "Optimal", "Good lateral tilt at release");
    if (v < 5) return _Info(kWarn, "Upright", "More side tilt for better loop & flight");
    return _Info(kWarn, "Excessive tilt", "Reduce lateral lean slightly");
  }

  String _arcLabel(double v) {
    if (v >= 45) return "High";
    if (v >= 15) return "Medium";
    return "Low";
  }

  _OverallInfo _overallFeedback(_BowlingMetrics m) {
    int issues = 0;

    _countIssues(_Info info) {
      if (info.color == kDanger) {
        issues += 2;
      } else if (info.color == kWarn) {
        issues += 1;
      }
    }

    if (m.type == BowlingType.fast) {
      _countIssues(_trunkFast(m.trunkLean));
      _countIssues(_armFast(m.armArc));
      _countIssues(_kneeFast(m.frontKnee));
      _countIssues(_headInfo(m.headPosition));
      _countIssues(_tiltFast(m.bodyTilt));
    } else {
      _countIssues(_trunkSpin(m.trunkLean));
      _countIssues(_armSpin(m.armArc));
      _countIssues(_kneeSpin(m.frontKnee));
      _countIssues(_headInfo(m.headPosition));
      _countIssues(_tiltSpin(m.bodyTilt));
    }

    if (issues >= 5) return _OverallInfo(kDanger, "Significant issues detected");
    if (issues >= 3) return _OverallInfo(kWarn, "Needs improvement");
    if (issues >= 1) return _OverallInfo(kWarn, "Minor adjustments needed");
    return _OverallInfo(kSuccess, "Good bowling action");
  }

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
