// Verification for Posture Analysis's frontal+sagittal dual-view assessment
// shape (backend/utils/motionLab.js's validatePostureResults/
// isPostureAssessmentComplete). Plain node + assert, no database, no HTTP —
// these are pure functions, tested directly. Full request/cooldown/
// idempotency coverage for posture assessments lives in test-motion-lab.js
// and test-motion-lab-eligibility.js (both updated to this shape already);
// this file is specifically about the shape itself: what's required, what's
// optional, and what "complete" means.
// Run: node test-posture-dual-view.js

const assert = require('assert');
const { validateResults, isPostureAssessmentComplete } = require('./utils/motionLab');

let passed = 0;
function check(label, fn) {
  try {
    fn();
    passed++;
    console.log('  ✓', label);
  } catch (e) {
    console.error('  ✗', label, '\n   ', e.message);
    process.exitCode = 1;
  }
}

const frontal = { results: [{ label: 'Shoulder tilt', value: '2.1°', detail: 'Within normal range' }] };
const sagittal = { results: [{ label: 'Forward head', value: '3.4cm', detail: 'Mild' }] };

console.log('Both views present — valid and complete:');

check('frontal + sagittal together is valid', () => {
  const r = validateResults('posture', { frontal, sagittal });
  assert.equal(r.valid, true);
});

check('isPostureAssessmentComplete is true only with both views', () => {
  assert.equal(isPostureAssessmentComplete({ frontal, sagittal }), true);
});

console.log('One view only — valid, but incomplete (never fabricated):');

check('frontal only is a valid save', () => {
  const r = validateResults('posture', { frontal });
  assert.equal(r.valid, true);
});

check('sagittal only is a valid save', () => {
  const r = validateResults('posture', { sagittal });
  assert.equal(r.valid, true);
});

check('frontal-only is reported incomplete, not silently treated as done', () => {
  assert.equal(isPostureAssessmentComplete({ frontal }), false);
  assert.equal(isPostureAssessmentComplete({ frontal, sagittal: null }), false);
});

check('sagittal-only is reported incomplete', () => {
  assert.equal(isPostureAssessmentComplete({ sagittal }), false);
});

check('explicit null for the missing view is accepted the same as omitting it', () => {
  const r = validateResults('posture', { frontal, sagittal: null });
  assert.equal(r.valid, true);
});

console.log('Neither view — rejected (never an empty assessment):');

check('empty object is rejected', () => {
  const r = validateResults('posture', {});
  assert.equal(r.valid, false);
});

check('both explicitly null is rejected', () => {
  const r = validateResults('posture', { frontal: null, sagittal: null });
  assert.equal(r.valid, false);
});

check('isPostureAssessmentComplete is false for an empty/null results object, not a crash', () => {
  assert.equal(isPostureAssessmentComplete({}), false);
  assert.equal(isPostureAssessmentComplete(null), false);
});

console.log('Malformed view data — rejected per view:');

check('a view with an empty measurements array is rejected', () => {
  const r = validateResults('posture', { frontal: { results: [] } });
  assert.equal(r.valid, false);
});

check('a measurement missing a required string field is rejected', () => {
  const r = validateResults('posture', {
    frontal: { results: [{ label: 'Shoulder tilt', value: '2.1°' }] }, // no detail
  });
  assert.equal(r.valid, false);
});

check('a non-object view (e.g. an array) is rejected', () => {
  const r = validateResults('posture', { frontal: [] });
  assert.equal(r.valid, false);
});

console.log('Shape discipline — the legacy single-mode payload is no longer accepted for NEW writes:');

check('the old {mode, results} shape is rejected going forward', () => {
  const r = validateResults('posture', { mode: 'frontal', results: [{ label: 'x', value: 'y', detail: 'z' }] });
  assert.equal(r.valid, false, 'mode/results at the top level are now unexpected keys, not the old schema');
});

check('an unexpected top-level field is rejected', () => {
  const r = validateResults('posture', { frontal, sagittal, extra: true });
  assert.equal(r.valid, false);
});

check('an unexpected field inside one view is rejected', () => {
  const r = validateResults('posture', { frontal: { results: frontal.results, extra: true } });
  assert.equal(r.valid, false);
});

console.log('Legacy single-mode migration normalization (routes/motionLabMigration.js):');

const { normalizeLegacyPostureResults } = require('./utils/motionLab');

check('a legacy frontal-mode record normalizes to {frontal: {results}}', () => {
  const normalized = normalizeLegacyPostureResults({ mode: 'frontal', results: frontal.results });
  assert.deepEqual(normalized, { frontal: { results: frontal.results } });
});

check('a legacy sagittal-mode record normalizes to {sagittal: {results}}', () => {
  const normalized = normalizeLegacyPostureResults({ mode: 'sagittal', results: sagittal.results });
  assert.deepEqual(normalized, { sagittal: { results: sagittal.results } });
});

check('the normalized legacy shape then passes full validation', () => {
  const normalized = normalizeLegacyPostureResults({ mode: 'frontal', results: frontal.results });
  const r = validateResults('posture', normalized);
  assert.equal(r.valid, true);
  assert.equal(isPostureAssessmentComplete(normalized), false, 'a single migrated view is still incomplete, never fabricated into a pair');
});

check('a payload already in the current shape is not treated as legacy (returns null)', () => {
  assert.equal(normalizeLegacyPostureResults({ frontal, sagittal }), null);
});

check('a genuinely malformed object (neither shape) returns null, not a crash', () => {
  assert.equal(normalizeLegacyPostureResults({ foo: 'bar' }), null);
  assert.equal(normalizeLegacyPostureResults(null), null);
  assert.equal(normalizeLegacyPostureResults([]), null);
});

console.log(`\n${passed} check(s) passed.`);
if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
