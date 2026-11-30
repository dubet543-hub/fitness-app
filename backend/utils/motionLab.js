// Motion Lab assessment validation — one validator per tool, matching the
// exact shape each Flutter screen already saves to its local history today:
//   lib/posture_screen.dart          → LocalLogStore.addPostureEntry({date, results: {frontal, sagittal}})
//   lib/running_analysis_screen.dart → LocalLogStore.addRunningEntry({date, trunkLean, kneeDrive, hipDrop, armSwing, headPosition, footStrike, cadence, overallScore})
//   lib/bowling_analysis_screen.dart → LocalLogStore.addBowlingEntry({date, type, trunkLean, armArc, frontKnee, headPosition, bodyTilt})
// `date` becomes this collection's top-level `assessedAt` field; everything
// else here is what's stored in `results`. Field names are taken verbatim
// from those save calls, not re-derived or guessed — note in particular that
// Running's persisted key is `kneeDrive`, not `kneeDriver` (the in-memory
// `RunningMetrics` class field name differs from what's actually saved).

const TOOLS = ['posture', 'running', 'bowling'];

function isFiniteNumber(v) {
  return typeof v === 'number' && Number.isFinite(v);
}

function isNonEmptyString(v) {
  return typeof v === 'string' && v.trim().length > 0;
}

function unexpectedKey(results, allowedKeys) {
  for (const key of Object.keys(results)) {
    if (!allowedKeys.has(key)) return key;
  }
  return null;
}

// ── Findings (scientific-accuracy upgrade) ──────────────────────────────
// A "Finding" is one structured, terminology-backed measurement — the unit
// the new interpretation layer is built from (see posture/running/bowling
// FINAL REPORT in-app docs for the full catalogue). This validator only
// checks STRUCTURE (every field present and the right type) — it has no
// opinion on which findings a given tool/view should contain; that catalogue
// lives in each tool's own Flutter-side findings module, by design, so this
// shared file doesn't need to change every time a tool's metric set does.
// `findings` is OPTIONAL on every tool's results: its absence just means
// this assessment predates the upgrade (or came from an older app build)
// and is treated as legacy, never rejected.
const INTERPRETATION_STATES = new Set([
  'within_reference', 'possible_deviation', 'review_suggested', 'inconclusive', 'unavailable',
]);
const CONFIDENCE_LEVELS = new Set(['high', 'moderate', 'low', 'unavailable']);

function validateFinding(f) {
  if (f == null || typeof f !== 'object' || Array.isArray(f)) return 'each finding must be an object';
  if (!isNonEmptyString(f.id)) return 'finding.id is required';
  if (!isNonEmptyString(f.label)) return 'finding.label is required';
  if (!isNonEmptyString(f.view)) return 'finding.view is required';
  if (f.value !== null && !isFiniteNumber(f.value)) return 'finding.value must be a number or null';
  if (typeof f.unit !== 'string') return 'finding.unit must be a string';
  if (!INTERPRETATION_STATES.has(f.interpretationState)) return 'finding.interpretationState is invalid';
  if (typeof f.interpretationText !== 'string') return 'finding.interpretationText must be a string';
  if (typeof f.formula !== 'string') return 'finding.formula must be a string';
  if (!Array.isArray(f.landmarksUsed) || f.landmarksUsed.some((l) => typeof l !== 'string')) {
    return 'finding.landmarksUsed must be an array of strings';
  }
  if (typeof f.referenceSource !== 'string') return 'finding.referenceSource must be a string';
  if (typeof f.limitations !== 'string') return 'finding.limitations must be a string';
  if (!CONFIDENCE_LEVELS.has(f.confidence)) return 'finding.confidence is invalid';
  return null;
}

function validateFindingsArray(findings) {
  if (findings === undefined) return null; // optional — legacy/no findings is fine
  if (!Array.isArray(findings)) return 'findings must be an array';
  for (const f of findings) {
    const err = validateFinding(f);
    if (err) return err;
  }
  return null;
}

// A single view's measurement array — the exact per-item shape the old
// single-mode payload used, unchanged (this is the measurement data itself,
// not the posture-scoring logic, which Phase 7 explicitly preserves).
function validatePostureViewResults(items) {
  if (!Array.isArray(items) || items.length === 0) {
    return 'results must be a non-empty array of measurements';
  }
  for (const item of items) {
    if (
      item == null || typeof item !== 'object' || Array.isArray(item) ||
      !isNonEmptyString(item.label) ||
      typeof item.value !== 'string' ||
      typeof item.detail !== 'string'
    ) {
      return 'each measurement needs a label, value and detail string';
    }
  }
  return null;
}

// Historical, on-device-only shape from before frontal+sagittal became a
// single assessment: { mode: 'frontal'|'sagittal', results: [...] } — one
// real captured view, not fabricated data. Only the admin-only migration
// endpoint (routes/motionLabMigration.js) ever sees this shape, for
// importing genuinely pre-existing local records; the live, athlete-facing
// POST /assessments only ever accepts the current dual-view shape below.
// Returns the normalized { frontal } or { sagittal } object, or null if
// `results` isn't in the legacy shape at all (the caller then tries it as
// current-shape data instead).
function normalizeLegacyPostureResults(results) {
  if (results == null || typeof results !== 'object' || Array.isArray(results)) return null;
  const { mode, results: items, ...rest } = results;
  if (mode !== 'frontal' && mode !== 'sagittal') return null;
  if (Object.keys(rest).length > 0) return null; // not the legacy shape — some other unexpected shape
  return { [mode]: { results: items } };
}

// Posture Assessment = up to two views (frontal, sagittal), saved together
// under one assessment/one idempotency key/one cooldown consumption. At
// least one view is required; either may be absent (null/undefined) — an
// assessment with only one view saves successfully but is INCOMPLETE
// (never a fabricated stand-in for the missing view — see
// isPostureAssessmentComplete below, which callers use to label it).
function validatePostureResults(results) {
  if (results == null || typeof results !== 'object' || Array.isArray(results)) {
    return 'results must be an object';
  }
  const { frontal, sagittal } = results;
  if (frontal == null && sagittal == null) {
    return 'posture results must include a frontal and/or sagittal view';
  }
  for (const [label, view] of [['frontal', frontal], ['sagittal', sagittal]]) {
    if (view == null) continue;
    if (view == null || typeof view !== 'object' || Array.isArray(view)) {
      return `posture results.${label} must be an object`;
    }
    const err = validatePostureViewResults(view.results);
    if (err) return `posture results.${label}.${err}`;
    const findingsErr = validateFindingsArray(view.findings);
    if (findingsErr) return `posture results.${label}.${findingsErr}`;
    const bad = unexpectedKey(view, new Set(['results', 'findings']));
    if (bad) return `unexpected field "${bad}" in posture results.${label}`;
  }
  const bad = unexpectedKey(results, new Set(['frontal', 'sagittal']));
  if (bad) return `unexpected field "${bad}" in posture results`;
  return null;
}

// Phase 6/7's "complete" vs "incomplete" assessment — true only when BOTH
// views are present, never inferred/fabricated from one view alone.
function isPostureAssessmentComplete(results) {
  return !!(results && results.frontal && results.sagittal);
}

function validateRunningResults(results) {
  if (results == null || typeof results !== 'object' || Array.isArray(results)) {
    return 'results must be an object';
  }
  const required = {
    trunkLean: isFiniteNumber,
    kneeDrive: isFiniteNumber,
    hipDrop: isFiniteNumber,
    armSwing: isFiniteNumber,
    headPosition: isFiniteNumber,
    cadence: isFiniteNumber,
    overallScore: isFiniteNumber,
    footStrike: isNonEmptyString,
  };
  for (const [key, check] of Object.entries(required)) {
    if (!check(results[key])) return `running results.${key} is missing or invalid`;
  }
  const findingsErr = validateFindingsArray(results.findings);
  if (findingsErr) return `running results.${findingsErr}`;
  const bad = unexpectedKey(results, new Set([...Object.keys(required), 'findings']));
  if (bad) return `unexpected field "${bad}" in running results`;
  return null;
}

function validateBowlingResults(results) {
  if (results == null || typeof results !== 'object' || Array.isArray(results)) {
    return 'results must be an object';
  }
  if (results.type !== 'fast' && results.type !== 'spin') {
    return 'bowling results.type must be "fast" or "spin"';
  }
  const required = {
    trunkLean: isFiniteNumber,
    armArc: isFiniteNumber,
    frontKnee: isFiniteNumber,
    headPosition: isFiniteNumber,
    bodyTilt: isFiniteNumber,
  };
  for (const [key, check] of Object.entries(required)) {
    if (!check(results[key])) return `bowling results.${key} is missing or invalid`;
  }
  const findingsErr = validateFindingsArray(results.findings);
  if (findingsErr) return `bowling results.${findingsErr}`;
  const bad = unexpectedKey(results, new Set(['type', ...Object.keys(required), 'findings']));
  if (bad) return `unexpected field "${bad}" in bowling results`;
  return null;
}

/// Returns { valid: true } or { valid: false, error: '<reason>' }. Never
/// throws — callers turn `error` into a 400 response.
function validateResults(tool, results) {
  const error =
    tool === 'posture' ? validatePostureResults(results) :
    tool === 'running' ? validateRunningResults(results) :
    tool === 'bowling' ? validateBowlingResults(results) :
    'unsupported tool';
  return error === null ? { valid: true } : { valid: false, error };
}

// True when an assessment was saved before the scientific-accuracy upgrade
// (or by an app build that predates it) — the ONLY signal used for this,
// never inferred from the shape of `results` itself. A legacy record's
// measurements are real, unaltered captures; they're just not yet backed by
// the new terminology/interpretation layer, and are never silently
// relabeled as if they were (see the comment on MotionLabAssessment's
// algorithmVersion field).
function isLegacyAssessment(doc) {
  return !doc || !doc.algorithmVersion;
}

module.exports = {
  TOOLS, validateResults, isPostureAssessmentComplete, normalizeLegacyPostureResults,
  validateFinding, validateFindingsArray, isLegacyAssessment,
  INTERPRETATION_STATES, CONFIDENCE_LEVELS,
};
