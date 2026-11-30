// Typed models for the server-side Motion Lab API (Step 19C.3's backend,
// wired up here in Step 19C.4A). These mirror the backend's actual
// contracts exactly:
//   backend/routes/motionLab.js             → endpoints, status codes, reason codes
//   backend/utils/motionLab.js               → per-tool results shape (validateResults)
//   backend/utils/motionLabEligibility.js    → REASON codes
//   backend/models/MotionLabAssessment.js    → persisted document shape
//
// `results` is intentionally NOT one rigid shape — Posture, Running and
// Bowling each save different fields (see each tool's typed class below,
// taken verbatim from the exact LocalLogStore.add*Entry(...) calls in
// lib/posture_screen.dart / lib/running_analysis_screen.dart /
// lib/bowling_analysis_screen.dart — not from the in-memory metrics
// classes, whose field names can differ, e.g. RunningMetrics.kneeDriver
// vs. the persisted key `kneeDrive`).

/// The three analysis tools the Motion Lab backend knows about. Matches
/// backend/utils/motionLab.js's `TOOLS` array exactly.
enum MotionLabTool { posture, running, bowling }

extension MotionLabToolApi on MotionLabTool {
  /// The exact string the backend expects/returns for this tool.
  String get apiValue => name;

  static MotionLabTool? fromApiValue(String? value) {
    for (final t in MotionLabTool.values) {
      if (t.apiValue == value) return t;
    }
    return null;
  }
}

/// Thrown when a server response can't be parsed into a typed model —
/// either malformed JSON shape or a tool/reason code this client build
/// doesn't recognise yet. Kept distinct from [MotionLabApiException] (which
/// is about the HTTP/business-logic outcome) so parsing failures are never
/// mistaken for a legitimate eligibility or cooldown answer.
class MotionLabParseException implements Exception {
  final String message;
  const MotionLabParseException(this.message);
  @override
  String toString() => 'MotionLabParseException: $message';
}

/// One structured, terminology-backed measurement — the unit the Motion Lab
/// scientific-accuracy upgrade's interpretation layer is built from. Mirrors
/// backend/utils/motionLab.js's `validateFinding` field-for-field. Optional
/// and additive on every tool's results: an assessment with no findings is
/// simply one saved before this upgrade (or by an older app build) and is
/// shown as legacy, never rejected or fabricated.
enum FindingInterpretation {
  withinReference, possibleDeviation, reviewSuggested, inconclusive, unavailable,
}

extension FindingInterpretationApi on FindingInterpretation {
  String get apiValue => switch (this) {
        FindingInterpretation.withinReference => 'within_reference',
        FindingInterpretation.possibleDeviation => 'possible_deviation',
        FindingInterpretation.reviewSuggested => 'review_suggested',
        FindingInterpretation.inconclusive => 'inconclusive',
        FindingInterpretation.unavailable => 'unavailable',
      };

  static FindingInterpretation fromApiValue(String? v) => switch (v) {
        'within_reference' => FindingInterpretation.withinReference,
        'possible_deviation' => FindingInterpretation.possibleDeviation,
        'review_suggested' => FindingInterpretation.reviewSuggested,
        'inconclusive' => FindingInterpretation.inconclusive,
        _ => FindingInterpretation.unavailable,
      };
}

enum FindingConfidence { high, moderate, low, unavailable }

extension FindingConfidenceApi on FindingConfidence {
  String get apiValue => name;
  static FindingConfidence fromApiValue(String? v) => switch (v) {
        'high' => FindingConfidence.high,
        'moderate' => FindingConfidence.moderate,
        'low' => FindingConfidence.low,
        _ => FindingConfidence.unavailable,
      };
}

class Finding {
  final String id;
  final String label;
  final String view;
  final double? value;
  final String unit;
  final FindingInterpretation interpretationState;
  final String interpretationText;
  final String formula;
  final List<String> landmarksUsed;
  final String referenceSource;
  final String limitations;
  final FindingConfidence confidence;

  const Finding({
    required this.id,
    required this.label,
    required this.view,
    required this.value,
    required this.unit,
    required this.interpretationState,
    required this.interpretationText,
    required this.formula,
    required this.landmarksUsed,
    required this.referenceSource,
    required this.limitations,
    required this.confidence,
  });

  factory Finding.fromJson(Map<String, dynamic> json) => Finding(
        id: json['id'] as String? ?? '',
        label: json['label'] as String? ?? '',
        view: json['view'] as String? ?? '',
        value: (json['value'] as num?)?.toDouble(),
        unit: json['unit'] as String? ?? '',
        interpretationState: FindingInterpretationApi.fromApiValue(json['interpretationState'] as String?),
        interpretationText: json['interpretationText'] as String? ?? '',
        formula: json['formula'] as String? ?? '',
        landmarksUsed: (json['landmarksUsed'] as List?)?.cast<String>() ?? const [],
        referenceSource: json['referenceSource'] as String? ?? '',
        limitations: json['limitations'] as String? ?? '',
        confidence: FindingConfidenceApi.fromApiValue(json['confidence'] as String?),
      );

  Map<String, dynamic> toJson() => {
        'id': id, 'label': label, 'view': view, 'value': value, 'unit': unit,
        'interpretationState': interpretationState.apiValue,
        'interpretationText': interpretationText, 'formula': formula,
        'landmarksUsed': landmarksUsed, 'referenceSource': referenceSource,
        'limitations': limitations, 'confidence': confidence.apiValue,
      };
}

List<Finding> _findingsFromJson(dynamic raw) {
  if (raw is! List) return const [];
  return raw.map((e) => Finding.fromJson(e as Map<String, dynamic>)).toList(growable: false);
}

/// One measurement row from a Posture assessment —
/// `{label, value, detail}` exactly as lib/posture_screen.dart saves it.
class PostureResultItem {
  final String label;
  final String value;
  final String detail;

  const PostureResultItem({required this.label, required this.value, required this.detail});

  factory PostureResultItem.fromJson(Map<String, dynamic> json) {
    final label = json['label'];
    final value = json['value'];
    final detail = json['detail'];
    if (label is! String || value is! String || detail is! String) {
      throw const MotionLabParseException('Malformed posture result item');
    }
    return PostureResultItem(label: label, value: value, detail: detail);
  }

  Map<String, dynamic> toJson() => {'label': label, 'value': value, 'detail': detail};
}

/// Base type for a tool's `results` payload. Each subtype's [toJson] must
/// produce exactly the fields the backend validator for that tool accepts —
/// an extra or missing field is a 400 (see backend/utils/motionLab.js's
/// `unexpectedKey` check), so these are intentionally not open-ended maps.
abstract class MotionLabResults {
  const MotionLabResults();
  MotionLabTool get tool;
  Map<String, dynamic> toJson();
}

/// One view's measurement list — `{results: [PostureResultItem, ...], findings: [...]}`.
/// [findings] is the new terminology/interpretation layer; empty on any
/// assessment saved before the scientific-accuracy upgrade (legacy).
class PostureViewResult {
  final List<PostureResultItem> results;
  final List<Finding> findings;
  const PostureViewResult({required this.results, this.findings = const []});

  factory PostureViewResult.fromJson(Map<String, dynamic> json) {
    final items = json['results'];
    if (items is! List) {
      throw const MotionLabParseException('Malformed posture view results');
    }
    return PostureViewResult(
      results: items
          .map((e) => PostureResultItem.fromJson(e as Map<String, dynamic>))
          .toList(growable: false),
      findings: _findingsFromJson(json['findings']),
    );
  }

  Map<String, dynamic> toJson() => {
        'results': results.map((r) => r.toJson()).toList(),
        if (findings.isNotEmpty) 'findings': findings.map((f) => f.toJson()).toList(),
      };
}

/// Posture Assessment — up to two views (frontal, sagittal), saved together:
/// `{frontal: {results:[...]}, sagittal: {results:[...]}}`. At least one
/// view is required; either may be absent, which [isComplete] reflects —
/// never a fabricated stand-in for a missing view (see
/// backend/utils/motionLab.js's isPostureAssessmentComplete, mirrored here).
class PostureResults extends MotionLabResults {
  final PostureViewResult? frontal;
  final PostureViewResult? sagittal;

  PostureResults({this.frontal, this.sagittal}) {
    if (frontal == null && sagittal == null) {
      throw const MotionLabParseException('Posture results must include a frontal and/or sagittal view');
    }
  }

  /// True only when both views are present.
  bool get isComplete => frontal != null && sagittal != null;

  @override
  MotionLabTool get tool => MotionLabTool.posture;

  factory PostureResults.fromJson(Map<String, dynamic> json) {
    // Legacy shape from before frontal+sagittal became one assessment
    // (`{mode: 'frontal'|'sagittal', results: [...]}`) — a real captured
    // view from an existing historical record, never fabricated. Normalizes
    // to the one populated view; the other view stays null, so a pre-
    // existing single-view assessment is never silently turned into a
    // "complete" one.
    if (json.containsKey('mode')) {
      final mode = json['mode'];
      final items = json['results'];
      if (mode is! String || items is! List) {
        throw const MotionLabParseException('Malformed legacy posture results payload');
      }
      final view = PostureViewResult.fromJson({'results': items});
      if (mode == 'frontal') return PostureResults(frontal: view);
      if (mode == 'sagittal') return PostureResults(sagittal: view);
      throw MotionLabParseException('Unknown posture mode "$mode"');
    }
    final frontalJson = json['frontal'];
    final sagittalJson = json['sagittal'];
    return PostureResults(
      frontal: frontalJson is Map<String, dynamic> ? PostureViewResult.fromJson(frontalJson) : null,
      sagittal: sagittalJson is Map<String, dynamic> ? PostureViewResult.fromJson(sagittalJson) : null,
    );
  }

  @override
  Map<String, dynamic> toJson() => {
        if (frontal != null) 'frontal': frontal!.toJson(),
        if (sagittal != null) 'sagittal': sagittal!.toJson(),
      };
}

/// Running: trunk lean, knee drive, hip drop, arm swing, head position,
/// dominant foot strike, cadence and overall score — the exact fields saved
/// by lib/running_analysis_screen.dart. Note the persisted key is
/// `kneeDrive`, not `kneeDriver`.
class RunningResults extends MotionLabResults {
  final double trunkLean;
  final double kneeDrive;
  final double hipDrop;
  final double armSwing;
  final double headPosition;
  final String footStrike;
  final double cadence;
  final double overallScore;
  final List<Finding> findings;

  const RunningResults({
    required this.trunkLean,
    required this.kneeDrive,
    required this.hipDrop,
    required this.armSwing,
    required this.headPosition,
    required this.footStrike,
    required this.cadence,
    required this.overallScore,
    this.findings = const [],
  });

  @override
  MotionLabTool get tool => MotionLabTool.running;

  static double _num(Map<String, dynamic> json, String key) {
    final v = json[key];
    if (v is num) return v.toDouble();
    throw MotionLabParseException('Malformed running results: "$key" is missing or not a number');
  }

  factory RunningResults.fromJson(Map<String, dynamic> json) {
    final footStrike = json['footStrike'];
    if (footStrike is! String) {
      throw const MotionLabParseException('Malformed running results: "footStrike" is missing or not a string');
    }
    return RunningResults(
      trunkLean: _num(json, 'trunkLean'),
      kneeDrive: _num(json, 'kneeDrive'),
      hipDrop: _num(json, 'hipDrop'),
      armSwing: _num(json, 'armSwing'),
      headPosition: _num(json, 'headPosition'),
      footStrike: footStrike,
      cadence: _num(json, 'cadence'),
      overallScore: _num(json, 'overallScore'),
      findings: _findingsFromJson(json['findings']),
    );
  }

  @override
  Map<String, dynamic> toJson() => {
        'trunkLean': trunkLean,
        'kneeDrive': kneeDrive,
        'hipDrop': hipDrop,
        'armSwing': armSwing,
        'headPosition': headPosition,
        'footStrike': footStrike,
        'cadence': cadence,
        'overallScore': overallScore,
        if (findings.isNotEmpty) 'findings': findings.map((f) => f.toJson()).toList(),
      };
}

/// Bowling: type ('fast'|'spin'), trunk lean, arm arc, front knee, head
/// position and body tilt — the exact fields saved by
/// lib/bowling_analysis_screen.dart. Note `framesAnalyzed` (present on the
/// in-memory `_BowlingMetrics`) is never persisted and has no field here.
class BowlingResults extends MotionLabResults {
  final String type; // 'fast' | 'spin'
  final double trunkLean;
  final double armArc;
  final double frontKnee;
  final double headPosition;
  final double bodyTilt;
  final List<Finding> findings;

  BowlingResults({
    required this.type,
    required this.trunkLean,
    required this.armArc,
    required this.frontKnee,
    required this.headPosition,
    required this.bodyTilt,
    this.findings = const [],
  }) {
    if (type != 'fast' && type != 'spin') {
      throw MotionLabParseException('Unknown bowling type "$type"');
    }
  }

  @override
  MotionLabTool get tool => MotionLabTool.bowling;

  static double _num(Map<String, dynamic> json, String key) {
    final v = json[key];
    if (v is num) return v.toDouble();
    throw MotionLabParseException('Malformed bowling results: "$key" is missing or not a number');
  }

  factory BowlingResults.fromJson(Map<String, dynamic> json) {
    final type = json['type'];
    if (type is! String) {
      throw const MotionLabParseException('Malformed bowling results: "type" is missing or not a string');
    }
    return BowlingResults(
      type: type,
      trunkLean: _num(json, 'trunkLean'),
      armArc: _num(json, 'armArc'),
      frontKnee: _num(json, 'frontKnee'),
      headPosition: _num(json, 'headPosition'),
      bodyTilt: _num(json, 'bodyTilt'),
      findings: _findingsFromJson(json['findings']),
    );
  }

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'trunkLean': trunkLean,
        'armArc': armArc,
        'frontKnee': frontKnee,
        'headPosition': headPosition,
        'bodyTilt': bodyTilt,
        if (findings.isNotEmpty) 'findings': findings.map((f) => f.toJson()).toList(),
      };
}

MotionLabResults _resultsFromJson(MotionLabTool tool, dynamic raw) {
  if (raw is! Map<String, dynamic>) {
    throw const MotionLabParseException('Malformed results payload: expected an object');
  }
  switch (tool) {
    case MotionLabTool.posture:
      return PostureResults.fromJson(raw);
    case MotionLabTool.running:
      return RunningResults.fromJson(raw);
    case MotionLabTool.bowling:
      return BowlingResults.fromJson(raw);
  }
}

/// A saved Motion Lab assessment, as returned by
/// `POST /api/motion-lab/assessments` and `GET /api/motion-lab/assessments`.
class MotionLabAssessment {
  final String id;
  final String athlete;
  final MotionLabTool tool;
  final DateTime assessedAt;
  final MotionLabResults results;
  final String idempotencyKey;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final String? algorithmVersion;
  final String? thresholdVersion;
  final Map<String, dynamic>? captureQuality;

  const MotionLabAssessment({
    required this.id,
    required this.athlete,
    required this.tool,
    required this.assessedAt,
    required this.results,
    required this.idempotencyKey,
    this.createdAt,
    this.updatedAt,
    this.algorithmVersion,
    this.thresholdVersion,
    this.captureQuality,
  });

  /// True when this record predates the scientific-accuracy upgrade (or was
  /// saved by an app build that predates it) — the display layer's signal to
  /// label it "Legacy / Not validated" rather than silently show it as if it
  /// carried the new interpretation layer.
  bool get isLegacy => algorithmVersion == null || algorithmVersion!.isEmpty;

  factory MotionLabAssessment.fromJson(Map<String, dynamic> json) {
    final id = json['_id'] ?? json['id'];
    final athlete = json['athlete'];
    final tool = MotionLabToolApi.fromApiValue(json['tool'] as String?);
    final assessedAtRaw = json['assessedAt'];
    final idempotencyKey = json['idempotencyKey'];

    if (id is! String) {
      throw const MotionLabParseException('Malformed assessment: missing id');
    }
    if (athlete is! String) {
      throw const MotionLabParseException('Malformed assessment: missing athlete');
    }
    if (tool == null) {
      throw MotionLabParseException('Malformed assessment: unrecognised tool "${json['tool']}"');
    }
    final assessedAt = assessedAtRaw is String ? DateTime.tryParse(assessedAtRaw) : null;
    if (assessedAt == null) {
      throw const MotionLabParseException('Malformed assessment: missing or invalid assessedAt');
    }
    if (idempotencyKey is! String) {
      throw const MotionLabParseException('Malformed assessment: missing idempotencyKey');
    }

    return MotionLabAssessment(
      id: id,
      athlete: athlete,
      tool: tool,
      assessedAt: assessedAt,
      results: _resultsFromJson(tool, json['results']),
      idempotencyKey: idempotencyKey,
      createdAt: _tryParseDate(json['createdAt']),
      updatedAt: _tryParseDate(json['updatedAt']),
      algorithmVersion: json['algorithmVersion'] as String?,
      thresholdVersion: json['thresholdVersion'] as String?,
      captureQuality: json['captureQuality'] as Map<String, dynamic>?,
    );
  }
}

DateTime? _tryParseDate(dynamic v) => v is String ? DateTime.tryParse(v) : null;

/// A page of assessment history from `GET /api/motion-lab/assessments`. The
/// endpoint itself returns a plain JSON array with no pagination envelope
/// (no total count), so [hasMore] is this client's own heuristic — a full
/// page (exactly [limit] items returned) means there may be more; it is not
/// a guarantee from the server.
class MotionLabHistoryPage {
  final List<MotionLabAssessment> items;
  final int limit;
  final int skip;

  const MotionLabHistoryPage({required this.items, required this.limit, required this.skip});

  bool get hasMore => items.length >= limit;
}

/// Reason codes from `GET /api/motion-lab/eligibility` and the
/// eligibility pre-check inside `POST /api/motion-lab/assessments`, mirrored
/// from backend/utils/motionLabEligibility.js's `REASON` map, plus
/// `COOLDOWN_RACE` which only ever appears from the POST endpoint's own
/// first-use race handling (backend/routes/motionLab.js), not from
/// checkEligibility() itself. [unknown] is the forward-compatible fallback
/// for any reason code this client build doesn't recognise yet — never
/// treated as eligible.
enum MotionLabReasonCode {
  ok,
  unsupportedTool,
  releaseHeldBack,
  subscriptionRequired,
  cooldownActive,
  cooldownRace,
  unknown,
}

MotionLabReasonCode _reasonCodeFromApi(String? value) => switch (value) {
      'OK' => MotionLabReasonCode.ok,
      'UNSUPPORTED_TOOL' => MotionLabReasonCode.unsupportedTool,
      'RELEASE_HELD_BACK' => MotionLabReasonCode.releaseHeldBack,
      'SUBSCRIPTION_REQUIRED' => MotionLabReasonCode.subscriptionRequired,
      'COOLDOWN_ACTIVE' => MotionLabReasonCode.cooldownActive,
      'COOLDOWN_RACE' => MotionLabReasonCode.cooldownRace,
      _ => MotionLabReasonCode.unknown,
    };

/// Response shape of `GET /api/motion-lab/eligibility`.
class MotionLabEligibility {
  final MotionLabTool tool;
  final bool eligible;
  final MotionLabReasonCode reasonCode;
  final DateTime? nextAvailableAt;

  const MotionLabEligibility({
    required this.tool,
    required this.eligible,
    required this.reasonCode,
    this.nextAvailableAt,
  });

  factory MotionLabEligibility.fromJson(Map<String, dynamic> json) {
    final tool = MotionLabToolApi.fromApiValue(json['tool'] as String?);
    final eligible = json['eligible'];
    if (tool == null) {
      throw MotionLabParseException('Malformed eligibility response: unrecognised tool "${json['tool']}"');
    }
    if (eligible is! bool) {
      throw const MotionLabParseException('Malformed eligibility response: missing eligible flag');
    }
    return MotionLabEligibility(
      tool: tool,
      eligible: eligible,
      reasonCode: _reasonCodeFromApi(json['reasonCode'] as String?),
      nextAvailableAt: _tryParseDate(json['nextAvailableAt']),
    );
  }
}

/// What kind of problem a Motion Lab API call failed with. Deliberately
/// distinct from a bare `Exception` string so a future caller can branch on
/// the kind (e.g. show a countdown for [cooldownActive]) without parsing
/// message text — and, per Step 19C.4A's explicit requirement, so a
/// [network] failure is always its own distinguishable case, never confused
/// with (or silently treated as) a real eligibility/permission answer.
enum MotionLabErrorKind {
  network,
  unauthenticated,
  forbidden,
  cooldownActive,
  invalidRequest,
  conflict,
  notFound,
  serverError,
}

class MotionLabApiException implements Exception {
  final MotionLabErrorKind kind;
  final String message;
  final String? reasonCode;
  final int? statusCode;
  final DateTime? nextAvailableAt;

  const MotionLabApiException({
    required this.kind,
    required this.message,
    this.reasonCode,
    this.statusCode,
    this.nextAvailableAt,
  });

  @override
  String toString() => message;
}
