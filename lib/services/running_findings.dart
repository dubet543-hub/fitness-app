// Running gait — Motion Lab scientific-accuracy upgrade (PART 5 of the
// user's master spec). Pure Dart, no camera/ML Kit dependency, so it's
// directly unit-testable with synthetic signals (see
// test/running_findings_test.dart) — lib/running_analysis_screen.dart feeds
// it plain per-frame signal lists it already collects during a recording.
//
// Scope/honesty constraints this file follows throughout (per PART 4/5):
//  * No real-world units (meters, m/s) are ever produced — a single
//    uncalibrated smartphone camera has no distance reference. Everything
//    stays in steps/min, milliseconds, degrees, or a dimensionless ratio.
//  * No injury prediction or diagnosis from an isolated angle.
//  * Where the sports-science literature has no consensus target (trunk
//    lean, knee flexion at contact, overstriding threshold — see citations
//    below), the Finding reports the measured value with
//    interpretationState `inconclusive` rather than inventing a pass/fail
//    cutoff. Where literature DOES support a band (cadence, foot-strike
//    angle), that's used, with the source cited and caveats kept.
//  * Dynamic Knee Valgus, Contralateral Pelvic Drop and Hip Adduction all
//    need a frontal or rear view to assess; this app's capture flow is
//    side-view only (see the setup screen's "Film from the side"
//    instruction) — those three are always reported `unavailable`, never
//    estimated from a side-on recording.

import '../models/motion_lab_models.dart';

/// One detected foot-contact event: when it happened and, if available, the
/// per-leg signals sampled near that instant.
class StepEvent {
  final DateTime at;
  final double? kneeFlexionDeg;
  final double? ankleHipHorizontalOffset;
  final double? footStrikeAngleDeg;

  const StepEvent({
    required this.at,
    this.kneeFlexionDeg,
    this.ankleHipHorizontalOffset,
    this.footStrikeAngleDeg,
  });
}

/// Finds local minima in [hipVerticalPositions] (normalized hip-y — image
/// coordinates, so a LOWER value here means the hip rode HIGHER on screen;
/// running's stride cycle produces one minimum per step as the body's
/// center of mass is highest mid-stance and settles between steps) that are
/// separated by at least [minSpacingMs] and whose dip has at least
/// [minProminence] relative depth — both reject sensor/detection noise from
/// being counted as a step. Returns the DateTime of each accepted event.
///
/// This directly replaces the earlier `cadence = (frameCount / 10) * 60`
/// calculation, which didn't look at motion at all — it just assumed a
/// fixed recording length and processed-frame rate, so it produced a near-
/// constant number regardless of how fast (or whether) the athlete was
/// actually moving. This function only ever reports a step where the
/// tracked signal actually, measurably moved.
List<DateTime> detectStepEvents({
  required List<double> hipVerticalPositions,
  required List<DateTime> timestamps,
  double minProminence = 0.01,
  int minSpacingMs = 250,
}) {
  if (hipVerticalPositions.length != timestamps.length || hipVerticalPositions.length < 5) {
    return const [];
  }
  final events = <DateTime>[];
  DateTime? lastEvent;
  for (var i = 1; i < hipVerticalPositions.length - 1; i++) {
    final prev = hipVerticalPositions[i - 1];
    final cur = hipVerticalPositions[i];
    final next = hipVerticalPositions[i + 1];
    final isLocalMin = cur <= prev && cur <= next && (cur < prev || cur < next);
    if (!isLocalMin) continue;
    // Prominence: how far this dip falls below its immediate neighbours —
    // a flat noisy signal produces near-zero-prominence "minima" that
    // aren't real steps.
    final prominence = ((prev - cur) + (next - cur)) / 2;
    if (prominence < minProminence) continue;
    final t = timestamps[i];
    if (lastEvent != null && t.difference(lastEvent).inMilliseconds < minSpacingMs) continue;
    events.add(t);
    lastEvent = t;
  }
  return events;
}

/// Nearest-sample lookup used to attach a per-frame signal (knee flexion,
/// ankle-hip offset, foot-strike angle) to a detected step event's instant,
/// without requiring the caller to align indices by hand. [samples] is
/// expected to be parallel to [timestamps] (one entry per processed frame),
/// with `double.nan` as the sentinel for "this signal wasn't computable on
/// this particular frame" (e.g. a knee/ankle/heel landmark was briefly
/// occluded) — those entries are skipped rather than treated as a real 0.0
/// measurement, so a step near an occluded frame falls back to the nearest
/// frame that actually had the signal instead of silently fabricating one.
double? _nearestSample(List<DateTime> timestamps, List<double> samples, DateTime at) {
  if (timestamps.isEmpty || timestamps.length != samples.length) return null;
  int? bestIdx;
  Duration? bestDiff;
  for (var i = 0; i < timestamps.length; i++) {
    if (samples[i].isNaN) continue;
    final diff = (timestamps[i].difference(at)).abs();
    if (bestDiff == null || diff < bestDiff) {
      bestDiff = diff;
      bestIdx = i;
    }
  }
  return bestIdx == null ? null : samples[bestIdx];
}

List<StepEvent> buildStepEvents({
  required List<DateTime> stepTimes,
  required List<DateTime> frameTimestamps,
  required List<double> kneeFlexionAngles,
  required List<double> ankleHipHorizontalOffsets,
  required List<double> footStrikeAngles,
}) {
  return [
    for (final t in stepTimes)
      StepEvent(
        at: t,
        kneeFlexionDeg: _nearestSample(frameTimestamps, kneeFlexionAngles, t),
        ankleHipHorizontalOffset: _nearestSample(frameTimestamps, ankleHipHorizontalOffsets, t),
        footStrikeAngleDeg: _nearestSample(frameTimestamps, footStrikeAngles, t),
      ),
  ];
}

double? _mean(Iterable<double> xs) {
  final list = xs.where((v) => !v.isNaN).toList();
  if (list.isEmpty) return null;
  return list.reduce((a, b) => a + b) / list.length;
}

FindingConfidence _confidenceForStepCount(int n) {
  if (n >= 8) return FindingConfidence.high;
  if (n >= 4) return FindingConfidence.moderate;
  if (n >= 2) return FindingConfidence.low;
  return FindingConfidence.unavailable;
}

const _twoDLimitation =
    'Single 2D camera, uncalibrated, side view only — a screening estimate, '
    'not a clinical or force-plate-grade measurement.';

/// Builds the full running-findings catalogue from per-frame signals already
/// collected during a recording (see lib/running_analysis_screen.dart). Only
/// ever reports a finding when the underlying signal genuinely supports it —
/// anything that needs a camera angle or validated threshold this capture
/// setup doesn't have comes back `unavailable`/`inconclusive`, never a
/// fabricated number or classification.
List<Finding> computeRunningFindings({
  required List<double> hipVerticalPositions,
  required List<DateTime> frameTimestamps,
  required List<double> trunkLeans,
  required List<double> kneeFlexionAngles,
  required List<double> ankleHipHorizontalOffsets,
  required List<double> footStrikeAngles,
}) {
  final stepTimes = detectStepEvents(
    hipVerticalPositions: hipVerticalPositions,
    timestamps: frameTimestamps,
  );
  final steps = buildStepEvents(
    stepTimes: stepTimes,
    frameTimestamps: frameTimestamps,
    kneeFlexionAngles: kneeFlexionAngles,
    ankleHipHorizontalOffsets: ankleHipHorizontalOffsets,
    footStrikeAngles: footStrikeAngles,
  );
  final stepConfidence = _confidenceForStepCount(steps.length);
  final enoughSteps = steps.length >= 4;

  final findings = <Finding>[];

  // ── Cadence ──────────────────────────────────────────────────────────
  double? cadence;
  if (steps.length >= 2) {
    final elapsedMs = steps.last.at.difference(steps.first.at).inMilliseconds;
    if (elapsedMs > 0) cadence = (steps.length - 1) / (elapsedMs / 60000.0);
  }
  findings.add(Finding(
    id: 'cadence',
    label: 'Cadence',
    view: 'side',
    value: cadence,
    unit: 'steps/min',
    interpretationState: cadence == null
        ? FindingInterpretation.unavailable
        : (!enoughSteps
            ? FindingInterpretation.inconclusive
            : (cadence < 150
                ? FindingInterpretation.possibleDeviation
                : FindingInterpretation.withinReference)),
    interpretationText: cadence == null
        ? 'Not enough detected steps in this recording to estimate cadence.'
        : 'Derived from the real time between ${steps.length} detected foot-contact '
            'events, not assumed from recording length. Research on step-rate '
            'manipulation (Heiderscheit et al., 2011, Med Sci Sports Exerc) and '
            'secondary summaries of that literature associate cadences below ~160 '
            'steps/min with a greater likelihood of overstriding; there is no '
            'single universal "optimal" cadence — it varies by runner height and '
            'build.',
    formula: 'steps/min = (detected step count − 1) ÷ elapsed time between first and last '
        'detected step, where a step is a local minimum in normalized hip vertical '
        'position at least 250ms apart and 1% of torso height deep.',
    landmarksUsed: const ['leftHip', 'rightHip'],
    referenceSource: 'Heiderscheit BC et al. (2011), Medicine & Science in Sports & '
        'Exercise — step rate manipulation and running mechanics; general cadence/'
        'overstriding framing summarized by TrainingPeaks and Nike running-cadence guides.',
    limitations: '$_twoDLimitation Hip-oscillation-based step detection can under- or '
        'over-count on a noisy or partially-occluded recording.',
    confidence: cadence == null ? FindingConfidence.unavailable : stepConfidence,
  ));

  // ── Step time / Stride time ─────────────────────────────────────────
  double? stepTimeMs;
  if (steps.length >= 2) {
    final intervals = <double>[];
    for (var i = 1; i < steps.length; i++) {
      intervals.add(steps[i].at.difference(steps[i - 1].at).inMilliseconds.toDouble());
    }
    stepTimeMs = _mean(intervals);
  }
  findings.add(Finding(
    id: 'step_time',
    label: 'Step Time',
    view: 'side',
    value: stepTimeMs,
    unit: 'ms',
    interpretationState: stepTimeMs == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: stepTimeMs == null
        ? 'Not enough detected steps to measure step time.'
        : 'Average time between consecutive detected foot contacts. A raw timing '
            'measurement feeding the cadence figure above — not independently judged '
            'against a reference range.',
    formula: 'Mean of the time intervals between consecutive detected step events.',
    landmarksUsed: const ['leftHip', 'rightHip'],
    referenceSource: '',
    limitations: _twoDLimitation,
    confidence: stepTimeMs == null ? FindingConfidence.unavailable : stepConfidence,
  ));

  double? strideTimeMs = stepTimeMs == null ? null : stepTimeMs * 2;
  findings.add(Finding(
    id: 'stride_time',
    label: 'Stride Time',
    view: 'side',
    value: strideTimeMs,
    unit: 'ms',
    interpretationState: strideTimeMs == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: strideTimeMs == null
        ? 'Not enough detected steps to estimate stride time.'
        : 'Approximated as twice the average step time (one stride = a full gait '
            'cycle of both legs). This recording does not distinguish which leg '
            'made each contact, so this is an approximation assuming a roughly '
            'symmetric gait, not a direct same-leg-to-same-leg measurement.',
    formula: 'stride time ≈ 2 × mean step time',
    landmarksUsed: const ['leftHip', 'rightHip'],
    referenceSource: '',
    limitations: '$_twoDLimitation Assumes left/right step symmetry, which this app does '
        'not independently verify.',
    confidence: strideTimeMs == null ? FindingConfidence.unavailable : stepConfidence,
  ));

  // ── Overstriding ─────────────────────────────────────────────────────
  final offsetsAtSteps = steps.map((s) => s.ankleHipHorizontalOffset).whereType<double>().toList();
  final meanOffset = _mean(offsetsAtSteps);
  findings.add(Finding(
    id: 'overstriding',
    label: 'Overstriding',
    view: 'side',
    value: meanOffset,
    unit: 'ratio (ankle-ahead-of-hip ÷ leg length)',
    interpretationState: meanOffset == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: meanOffset == null
        ? 'Not enough detected foot-contact events to assess foot placement relative to the hip.'
        : 'How far the leading ankle sits ahead of the hip, normalized by leg '
            'length, at each detected foot-contact. Overstriding (landing well '
            'ahead of the body\'s center of mass) is linked in the literature to '
            'increased braking forces, but there is no validated numeric cutoff '
            'for this specific 2D single-camera measurement — the value is '
            'reported for technical review, not auto-classified as normal or '
            'excessive.',
    formula: '(ankle.x − hip.x) ÷ (hip-to-ankle segment length), sampled at each detected step.',
    landmarksUsed: const ['leftHip', 'leftAnkle'],
    referenceSource: 'General overstriding/braking-force framing: Heiderscheit BC et al. '
        '(2011); TrainingPeaks summary of step-rate/overstriding literature.',
    limitations: '$_twoDLimitation No independently validated threshold exists for this '
        'exact measurement method.',
    confidence: meanOffset == null ? FindingConfidence.unavailable : FindingConfidence.low,
  ));

  // ── Trunk lean ───────────────────────────────────────────────────────
  final meanTrunkLean = _mean(trunkLeans);
  findings.add(Finding(
    id: 'trunk_lean',
    label: 'Trunk Lean',
    view: 'side',
    value: meanTrunkLean,
    unit: 'deg',
    interpretationState: meanTrunkLean == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: meanTrunkLean == null
        ? 'No trunk measurement available from this recording.'
        : 'Forward trunk lean from vertical, averaged across the recording. '
            'Controlled studies (Warrener et al.) found that increasing forward '
            'trunk flexion beyond a runner\'s own natural posture raised loading '
            'rate and impact force, but no single target/optimal trunk-lean angle '
            'is established in the literature — this value is reported for '
            'technical review, not scored against a fixed "good" range.',
    formula: 'Angle between the shoulder-midpoint→hip-midpoint vector and true vertical.',
    landmarksUsed: const ['leftShoulder', 'rightShoulder', 'leftHip', 'rightHip'],
    referenceSource: 'Warrener A et al. — effect of trunk flexion angle on running loading/'
        'lower-limb mechanics (forward-trunk-lean studies).',
    limitations: _twoDLimitation,
    confidence: meanTrunkLean == null ? FindingConfidence.unavailable : FindingConfidence.moderate,
  ));

  // ── Knee flexion at initial contact / during stance ────────────────
  final kneeAtContact = steps.map((s) => s.kneeFlexionDeg).whereType<double>().toList();
  final meanKneeAtContact = _mean(kneeAtContact);
  findings.add(Finding(
    id: 'knee_flexion_contact',
    label: 'Knee Flexion at Initial Contact',
    view: 'side',
    value: meanKneeAtContact,
    unit: 'deg',
    interpretationState: meanKneeAtContact == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: meanKneeAtContact == null
        ? 'Not enough detected foot-contact events to measure knee angle at contact.'
        : 'Knee flexion angle (hip–knee–ankle) at each detected foot-contact '
            'instant, averaged. Research on trunk posture found forward lean '
            'changes knee/hip flexion at contact, but no consensus target knee-'
            'flexion value at initial contact exists in the literature — reported '
            'for technical review.',
    formula: 'Angle at the knee between the hip→knee and ankle→knee vectors, sampled at '
        'each detected step.',
    landmarksUsed: const ['leftHip', 'leftKnee', 'leftAnkle'],
    referenceSource: 'Forward-trunk-lean / initial-contact knee-and-hip-flexion coupling '
        'literature (2016 forward trunk lean study).',
    limitations: _twoDLimitation,
    confidence: meanKneeAtContact == null ? FindingConfidence.unavailable : stepConfidence,
  ));

  final validKneeAngles = kneeFlexionAngles.where((v) => !v.isNaN).toList();
  double? kneeStanceRange;
  if (validKneeAngles.length >= 5) {
    kneeStanceRange = validKneeAngles.reduce((a, b) => a > b ? a : b) -
        validKneeAngles.reduce((a, b) => a < b ? a : b);
  }
  findings.add(Finding(
    id: 'knee_flexion_stance_range',
    label: 'Knee Flexion Range (Stance)',
    view: 'side',
    value: kneeStanceRange,
    unit: 'deg',
    interpretationState:
        kneeStanceRange == null ? FindingInterpretation.unavailable : FindingInterpretation.inconclusive,
    interpretationText: kneeStanceRange == null
        ? 'Not enough frames to measure knee flexion range.'
        : 'Spread between the most extended and most flexed knee angle measured '
            'across the whole recording (a simplified proxy for stance-phase knee '
            'excursion, not a per-stride stance/swing split) — no established '
            'reference range for this exact method, reported for technical review.',
    formula: 'max(knee flexion angle) − min(knee flexion angle) across all processed frames.',
    landmarksUsed: const ['leftHip', 'leftKnee', 'leftAnkle'],
    referenceSource: '',
    limitations: '$_twoDLimitation Whole-recording range, not isolated to a single '
        'stance phase — true stance/swing separation was not reliable enough to '
        'report independently from this capture setup.',
    confidence: kneeStanceRange == null ? FindingConfidence.unavailable : FindingConfidence.low,
  ));

  // ── Foot-strike pattern ──────────────────────────────────────────────
  final strikeAngles = steps.map((s) => s.footStrikeAngleDeg).whereType<double>().toList();
  final meanStrikeAngle = _mean(strikeAngles.isNotEmpty ? strikeAngles : footStrikeAngles);
  String? pattern;
  if (meanStrikeAngle != null) {
    if (meanStrikeAngle > 8) {
      pattern = 'Rearfoot (heel) strike';
    } else if (meanStrikeAngle >= -1.6) {
      pattern = 'Midfoot strike';
    } else {
      pattern = 'Forefoot strike';
    }
  }
  findings.add(Finding(
    id: 'foot_strike_pattern',
    label: 'Foot-Strike Pattern',
    view: 'side',
    value: meanStrikeAngle,
    unit: 'deg (foot-strike angle)',
    interpretationState: pattern == null ? FindingInterpretation.unavailable : FindingInterpretation.withinReference,
    interpretationText: pattern == null
        ? 'Not enough heel/foot landmark data to classify foot-strike pattern.'
        : '$pattern. All three patterns are common in distance running (rearfoot '
            'strike is the most prevalent at the recreational/sub-elite level) — '
            'this is a descriptive classification, not a deviation. Some studies '
            'report a higher retrospective injury rate in rearfoot strikers versus '
            'non-rearfoot strikers, but the evidence is mixed and this is not a '
            'diagnosis.',
    formula: strikeAngles.isNotEmpty
        ? 'Angle of the heel→forefoot-index line relative to horizontal at each detected '
            'foot-contact (>8° dorsiflexion = rearfoot, −1.6°..8° = midfoot, <−1.6° = '
            'forefoot — footstrike-angle convention).'
        : 'Fallback heuristic: heel-to-ankle vertical pixel separation per frame '
            '(foot-index landmark unavailable in this recording) — coarser than the '
            'angle-based method above.',
    landmarksUsed: strikeAngles.isNotEmpty
        ? const ['leftHeel', 'leftFootIndex', 'leftAnkle']
        : const ['leftHeel', 'leftAnkle'],
    referenceSource: 'Footstrike-angle classification convention and injury-rate discussion: '
        '"Footstrike Patterns in Runners: Concepts, Classifications, Techniques, and '
        'Implications for Running-Related Injuries" (2020 review).',
    limitations: _twoDLimitation,
    confidence: pattern == null
        ? FindingConfidence.unavailable
        : (strikeAngles.isNotEmpty ? FindingConfidence.moderate : FindingConfidence.low),
  ));

  // ── Frontal/rear-plane metrics — not measurable from a side-view capture ──
  for (final (id, label) in const [
    ('dynamic_knee_valgus', 'Dynamic Knee Valgus'),
    ('contralateral_pelvic_drop', 'Contralateral Pelvic Drop'),
    ('hip_adduction', 'Hip Adduction'),
  ]) {
    findings.add(Finding(
      id: id,
      label: label,
      view: 'frontal/rear',
      value: null,
      unit: '',
      interpretationState: FindingInterpretation.unavailable,
      interpretationText: 'Not measurable from this recording: $label requires a frontal '
          'or rear camera view to assess frontal-plane alignment. This app\'s running '
          'capture is side-view only.',
      formula: '',
      landmarksUsed: const [],
      referenceSource: '',
      limitations: 'Requires a frontal or rear-view recording, not currently supported by '
          'this capture flow.',
      confidence: FindingConfidence.unavailable,
    ));
  }

  return findings;
}
