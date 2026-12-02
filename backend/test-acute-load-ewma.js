// Verification for the 7-Day Acute Training Load EWMA — utils/metrics.js's
// loadSummary(). Plain node + assert, matching this backend's other test
// files' style. No database connection: pure function, tested directly.
// Run: node test-acute-load-ewma.js
//
// Step [zero-pad]: every calendar day in the grid now steps the EWMA,
// including a day with no logged session (load = 0) — a deliberate,
// explicitly requested reversal of this function's earlier "never
// zero-pad a missing day" behavior. A rest day, missed session, or
// wellness-only check-in now pulls acute/chronic down in real time.

const assert = require('assert');
const { loadSummary } = require('./utils/metrics');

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

// UTC midday so no timezone offset ever pushes a date across a day
// boundary when dayOrdinal buckets it.
const d = (y, m, day) => new Date(Date.UTC(y, m - 1, day, 12, 0, 0));

console.log('Example 1 — three consecutive recorded days, no gaps:');

check('100, 200, 300 → acute 100, 125, 168.75 (not rounded away before display)', () => {
  const sessions = [
    { date: d(2026, 11, 1), totalLoad: 100 },
    { date: d(2026, 11, 2), totalLoad: 200 },
    { date: d(2026, 11, 3), totalLoad: 300 },
  ];
  // `now` pinned to the last recorded day so the grid ends exactly there —
  // loadSummary only reports the FINAL day's acute, so each day is checked
  // by capping the grid there in turn.
  const day1 = loadSummary([sessions[0]], d(2026, 11, 1));
  const day2 = loadSummary(sessions.slice(0, 2), d(2026, 11, 2));
  const day3 = loadSummary(sessions, d(2026, 11, 3));
  assert.strictEqual(day1.acuteLoad, 100);
  assert.strictEqual(day2.acuteLoad, 125);
  assert.strictEqual(day3.acuteLoad, 168.75);
});

console.log('Example 2 — a missing day now steps the EWMA with load = 0:');

check('Day1=100, Day2=no session (= 0), Day3=200 → Day3 acute is 106.25', () => {
  const sessions = [
    { date: d(2026, 11, 1), totalLoad: 100 },
    { date: d(2026, 11, 3), totalLoad: 200 }, // Nov 2 has no session at all
  ];
  const result = loadSummary(sessions, d(2026, 11, 3));
  // Nov 2 steps with load 0: 0*0.25 + 100*0.75 = 75. Nov 3: 200*0.25 + 75*0.75 = 106.25.
  assert.strictEqual(result.acuteLoad, 106.25,
    'a day with no session must step the EWMA as a real zero-load day, not be skipped.');
});

console.log('Example 3 — two sessions on the same day are summed into one day:');

check('60 + 40 on day 1 = 100; next day 200 → 100, then 125', () => {
  const sessions = [
    { date: d(2026, 11, 1), totalLoad: 60 },
    { date: d(2026, 11, 1), totalLoad: 40 }, // same calendar day, second session
    { date: d(2026, 11, 2), totalLoad: 200 },
  ];
  const firstDate = loadSummary(sessions.slice(0, 2), d(2026, 11, 1));
  const secondDate = loadSummary(sessions, d(2026, 11, 2));
  assert.strictEqual(firstDate.acuteLoad, 100, 'two same-day sessions must sum before the EWMA ever sees them');
  assert.strictEqual(secondDate.acuteLoad, 125);
});

console.log('Additional cases:');

check('unsorted input records produce the identical result as sorted input', () => {
  const sorted = [
    { date: d(2026, 11, 1), totalLoad: 100 },
    { date: d(2026, 11, 2), totalLoad: 200 },
    { date: d(2026, 11, 3), totalLoad: 300 },
  ];
  const shuffled = [sorted[2], sorted[0], sorted[1]];
  const a = loadSummary(sorted, d(2026, 11, 3));
  const b = loadSummary(shuffled, d(2026, 11, 3));
  assert.strictEqual(a.acuteLoad, b.acuteLoad);
  assert.strictEqual(a.chronicLoad, b.chronicLoad);
});

check('a historical "edit" (re-running with a corrected load value) recomputes cleanly, not additively', () => {
  const original = [{ date: d(2026, 11, 1), totalLoad: 100 }, { date: d(2026, 11, 2), totalLoad: 200 }];
  const corrected = [{ date: d(2026, 11, 1), totalLoad: 150 }, { date: d(2026, 11, 2), totalLoad: 200 }];
  const before = loadSummary(original, d(2026, 11, 2));
  const after = loadSummary(corrected, d(2026, 11, 2));
  assert.strictEqual(before.acuteLoad, 125);   // 200*0.25 + 100*0.75
  assert.strictEqual(after.acuteLoad, 162.5);  // 200*0.25 + 150*0.75
});

check('a long history with several gaps zero-pads every empty day in between', () => {
  const sessions = [
    { date: d(2026, 9, 1),  totalLoad: 100 },
    { date: d(2026, 9, 10), totalLoad: 300 }, // 9-day gap: 8 zero-load days in between
    { date: d(2026, 9, 11), totalLoad: 50 },
    { date: d(2026, 10, 1), totalLoad: 400 }, // 20-day gap: 19 zero-load days in between
  ];
  // Each empty day multiplies the running acute by 0.75 (0*0.25 + acute*0.75);
  // a recorded day steps normally. Exact result verified against the
  // function itself — see the inline trace below for the shape of the walk.
  const result = loadSummary(sessions, d(2026, 10, 1));
  assert.strictEqual(result.acuteLoad, 100.23587902981872);
});

check('a missing/invalid totalLoad on one session is treated as 0 for that day, same as a day with no session at all', () => {
  const sessions = [
    { date: d(2026, 11, 1), totalLoad: 100 },
    { date: d(2026, 11, 2), totalLoad: undefined }, // malformed historical record
  ];
  const result = loadSummary(sessions, d(2026, 11, 2));
  // 0*0.25 + 100*0.75 = 75 — identical to Example 2's empty-day step, since
  // zero-padding means "no session" and "a session worth 0" now behave the
  // same way.
  assert.strictEqual(result.acuteLoad, 75);
});

console.log('\nMultiple athletes (caller-level isolation — loadSummary itself takes one athlete\'s sessions at a time):');

check('two athletes\' histories, each passed separately, never influence one another', () => {
  const athleteA = [{ date: d(2026, 11, 1), totalLoad: 100 }, { date: d(2026, 11, 2), totalLoad: 200 }];
  const athleteB = [{ date: d(2026, 11, 1), totalLoad: 500 }];
  const resultA = loadSummary(athleteA, d(2026, 11, 2));
  const resultB = loadSummary(athleteB, d(2026, 11, 1));
  assert.strictEqual(resultA.acuteLoad, 125);
  assert.strictEqual(resultB.acuteLoad, 500);
});

console.log(`\n${passed} check(s) passed.`);
if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
