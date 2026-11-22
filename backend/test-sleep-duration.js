// Verification for Sleep Logging's automatic Sleep Duration — real
// date+time instants (sleepFellAsleepAt/sleepWokeUpAt), computed and
// validated server-side, never trusting a manually supplied value, with
// full backward compatibility for historical HH:MM-only records. Plain
// node + assert, no database connection: the model's exported pure
// helpers are tested directly (pre('save') hooks only run on a real
// .save() call, which needs a live DB — these are tested without one).
// Run: node test-sleep-duration.js

const assert = require('assert');
const { sleepMinutesFromInstants, computeSleepMetrics } = require('./models/TrainingSession');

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

const iso = (y, m, d, h, min) => new Date(Date.UTC(y, m - 1, d, h, min)).toISOString();

console.log('Worked examples from the spec:');

check('11:00 PM to 7:00 AM next day = 8 hours (480 minutes)', () => {
  const mins = sleepMinutesFromInstants(iso(2026, 11, 1, 23, 0), iso(2026, 11, 2, 7, 0), 0);
  assert.strictEqual(mins, 480);
});

check('10:30 PM to 6:15 AM next day = 7 hours 45 minutes (465 minutes)', () => {
  const mins = sleepMinutesFromInstants(iso(2026, 11, 1, 22, 30), iso(2026, 11, 2, 6, 15), 0);
  assert.strictEqual(mins, 465);
});

check('12:15 AM to 8:00 AM same day = 7 hours 45 minutes (465 minutes)', () => {
  const mins = sleepMinutesFromInstants(iso(2026, 11, 2, 0, 15), iso(2026, 11, 2, 8, 0), 0);
  assert.strictEqual(mins, 465);
});

console.log('Awake periods:');

check('a recorded disturbance is subtracted from the raw span', () => {
  const mins = sleepMinutesFromInstants(iso(2026, 11, 1, 23, 0), iso(2026, 11, 2, 7, 0), 30);
  assert.strictEqual(mins, 450); // 480 - 30
});

console.log('Implausible / invalid timestamps:');

check('woke up BEFORE fell asleep is rejected (null), never a negative duration', () => {
  const mins = sleepMinutesFromInstants(iso(2026, 11, 2, 7, 0), iso(2026, 11, 1, 23, 0), 0);
  assert.strictEqual(mins, null);
});

check('an identical fell-asleep and woke-up instant is rejected (zero duration), not accepted as 0', () => {
  const mins = sleepMinutesFromInstants(iso(2026, 11, 1, 23, 0), iso(2026, 11, 1, 23, 0), 0);
  assert.strictEqual(mins, null);
});

check('an excessive duration (over 24h) is rejected, not silently accepted', () => {
  const mins = sleepMinutesFromInstants(iso(2026, 11, 1, 0, 0), iso(2026, 11, 3, 1, 0), 0);
  assert.strictEqual(mins, null);
});

check('an unparsable timestamp is rejected, not treated as epoch', () => {
  const mins = sleepMinutesFromInstants('not-a-date', iso(2026, 11, 2, 7, 0), 0);
  assert.strictEqual(mins, null);
});

check('either timestamp missing falls back to null (caller uses the legacy path)', () => {
  assert.strictEqual(sleepMinutesFromInstants(null, iso(2026, 11, 2, 7, 0), 0), null);
  assert.strictEqual(sleepMinutesFromInstants(iso(2026, 11, 1, 23, 0), null, 0), null);
});

console.log('computeSleepMetrics — instant-based path preferred, legacy path as fallback:');

check('when both instants are present and valid, they are authoritative over the legacy HH:MM fields', () => {
  const doc = {
    sleepTimeToBed: '22:00', sleepWakeUpTime: '06:00', // legacy fields present too
    sleepFellAsleepAt: iso(2026, 11, 1, 23, 0),
    sleepWokeUpAt: iso(2026, 11, 2, 7, 0),
  };
  const { sleepMinutes } = computeSleepMetrics(doc);
  assert.strictEqual(sleepMinutes, 480, 'must use the instants (8h), not the legacy 22:00→06:00 span (8h — same here by'
    + ' design of this fixture, see the next test for a case where they genuinely disagree)');
});

check('when the instants and legacy fields DISAGREE, the instants win', () => {
  const doc = {
    sleepTimeToBed: '22:00', sleepWakeUpTime: '09:00', // legacy span would be 11h
    sleepFellAsleepAt: iso(2026, 11, 1, 23, 0),
    sleepWokeUpAt: iso(2026, 11, 2, 7, 0), // instants say 8h
  };
  const { sleepMinutes } = computeSleepMetrics(doc);
  assert.strictEqual(sleepMinutes, 480, 'the real timestamps must win over the coarser legacy fields');
});

check('a historical record with NO instant fields at all computes exactly as before (legacy HH:MM path)', () => {
  const doc = { sleepTimeToBed: '22:00', sleepFellAsleep: '22:20', sleepWakeUpTime: '06:00', sleepOutOfBedTime: '06:10' };
  const { sleepMinutes } = computeSleepMetrics(doc);
  // 22:20 -> 06:00, wrapped: (360 - 1340 + 1440) = 460 minutes, no disturbance.
  assert.strictEqual(sleepMinutes, 460);
});

check('an implausible instant PAIR (woke before fell asleep) falls back to the legacy computation, not a crash', () => {
  const doc = {
    sleepTimeToBed: '22:00', sleepFellAsleep: '22:20', sleepWakeUpTime: '06:00',
    sleepFellAsleepAt: iso(2026, 11, 2, 7, 0),  // deliberately reversed/corrupt
    sleepWokeUpAt: iso(2026, 11, 1, 23, 0),
  };
  const { sleepMinutes } = computeSleepMetrics(doc);
  assert.strictEqual(sleepMinutes, 460, 'falls back to the legacy HH:MM path rather than trusting corrupt instants');
});

check('disturbance minutes are still subtracted when using the instant-based path', () => {
  const doc = {
    sleepTimeToBed: '22:00', sleepWakeUpTime: '06:00',
    sleepFellAsleepAt: iso(2026, 11, 1, 23, 0),
    sleepWokeUpAt: iso(2026, 11, 2, 7, 0),
    sleepDisturbances: true,
    sleepDisturbanceMinutes: 20,
  };
  const { sleepMinutes } = computeSleepMetrics(doc);
  assert.strictEqual(sleepMinutes, 460); // 480 - 20
});

console.log(`\n${passed} check(s) passed.`);
if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
