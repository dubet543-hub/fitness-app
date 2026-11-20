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

/// Posture: `{mode: 'frontal'|'sagittal', results: [PostureResultItem, ...]}`.
class PostureResults extends MotionLabResults {
  final String mode; // 'frontal' | 'sagittal'
  final List<PostureResultItem> results;

  PostureResults({required this.mode, required this.results}) {
    if (mode != 'frontal' && mode != 'sagittal') {
      throw MotionLabParseException('Unknown posture mode "$mode"');
    }
  }

  @override
  MotionLabTool get tool => MotionLabTool.posture;

  factory PostureResults.fromJson(Map<String, dynamic> json) {
    final mode = json['mode'];
    final items = json['results'];
    if (mode is! String || items is! List) {
      throw const MotionLabParseException('Malformed posture results payload');
    }
    return PostureResults(
      mode: mode,
      results: items
          .map((e) => PostureResultItem.fromJson(e as Map<String, dynamic>))
          .toList(growable: false),
    );
  }

  @override
  Map<String, dynamic> toJson() =>
      {'mode': mode, 'results': results.map((r) => r.toJson()).toList()};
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

  const RunningResults({
    required this.trunkLean,
    required this.kneeDrive,
    required this.hipDrop,
    required this.armSwing,
    required this.headPosition,
    required this.footStrike,
    required this.cadence,
    required this.overallScore,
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

  BowlingResults({
    required this.type,
    required this.trunkLean,
    required this.armArc,
    required this.frontKnee,
    required this.headPosition,
    required this.bodyTilt,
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

  const MotionLabAssessment({
    required this.id,
    required this.athlete,
    required this.tool,
    required this.assessedAt,
    required this.results,
    required this.idempotencyKey,
    this.createdAt,
    this.updatedAt,
  });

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
