// Motion Lab assessment validation — one validator per tool, matching the
// exact shape each Flutter screen already saves to its local history today:
//   lib/posture_screen.dart          → LocalLogStore.addPostureEntry({date, mode, results})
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

function validatePostureResults(results) {
  if (results == null || typeof results !== 'object' || Array.isArray(results)) {
    return 'results must be an object';
  }
  const { mode, results: items } = results;
  if (mode !== 'frontal' && mode !== 'sagittal') {
    return 'posture results.mode must be "frontal" or "sagittal"';
  }
  if (!Array.isArray(items) || items.length === 0) {
    return 'posture results.results must be a non-empty array of measurements';
  }
  for (const item of items) {
    if (
      item == null || typeof item !== 'object' || Array.isArray(item) ||
      !isNonEmptyString(item.label) ||
      typeof item.value !== 'string' ||
      typeof item.detail !== 'string'
    ) {
      return 'each posture measurement needs a label, value and detail string';
    }
  }
  const bad = unexpectedKey(results, new Set(['mode', 'results']));
  if (bad) return `unexpected field "${bad}" in posture results`;
  return null;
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
  const bad = unexpectedKey(results, new Set(Object.keys(required)));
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
  const bad = unexpectedKey(results, new Set(['type', ...Object.keys(required)]));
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

module.exports = { TOOLS, validateResults };
