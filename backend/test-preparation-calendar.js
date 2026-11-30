// Verification for the Tournament Preparation Calendar formula, both lookup
// tables, and its routes. Plain node + assert, no test framework — same
// style as test-motion-lab.js. Run: node test-preparation-calendar.js

const assert = require('assert');

let passed = 0;
function check(label, fn) {
  try {
    const r = fn();
    if (r && typeof r.then === 'function') {
      return r.then(
        () => { passed++; console.log('  ✓', label); },
        (e) => { console.error('  ✗', label, '\n   ', e.message); process.exitCode = 1; },
      );
    }
    passed++;
    console.log('  ✓', label);
  } catch (e) {
    console.error('  ✗', label, '\n   ', e.message);
    process.exitCode = 1;
  }
}

function stub(relPath, exports) {
  const full = require.resolve(relPath);
  delete require.cache[full];
  require.cache[full] = { id: full, filename: full, loaded: true, exports };
}

// ── Pure formula + tables ────────────────────────────────────────────────
console.log('weeksForPreparation / protocolFor:');

const {
  weeksForPreparation, protocolFor, DAYS_TABLE, T20_TABLE, rowForWeek, competitionRows,
} = require('./utils/preparationCalendar');

check('documented test case 1: 15 Nov 2026 -> 2 Feb 2027 = 10.29 weeks, Standard Periodization', () => {
  const weeks = weeksForPreparation('2026-11-15', '2027-02-02');
  assert.equal(weeks.toFixed(2), '10.29');
  assert.equal(protocolFor(weeks), 'Standard Periodization (GPP + SPP)');
});

check('documented test case 2: 1 Jun 2026 -> 2 Jun 2026 = -0.86 weeks, Tapering & Priming Protocol', () => {
  const weeks = weeksForPreparation('2026-06-01', '2026-06-02');
  assert.equal(weeks.toFixed(2), '-0.86');
  assert.equal(protocolFor(weeks), 'Tapering & Priming Protocol');
});

check('protocol threshold boundary: exactly 0.1 weeks is NOT Tapering (strict <)', () => {
  assert.equal(protocolFor(0.1), 'Pre Competition Phase');
  assert.equal(protocolFor(0.099999), 'Tapering & Priming Protocol');
});

check('protocol threshold boundary: exactly 3.1 weeks is NOT Pre Competition (strict <)', () => {
  assert.equal(protocolFor(3.1), 'Standard Periodization (GPP + SPP)');
  assert.equal(protocolFor(3.099999), 'Pre Competition Phase');
});

check('a negative weeksForPreparation value is preserved exactly, not clamped to 0', () => {
  const weeks = weeksForPreparation('2027-01-01', '2026-06-01'); // start before current
  assert.ok(weeks < 0);
});

check('month/year boundary: current date in one year, start in the next', () => {
  const weeks = weeksForPreparation('2026-12-20', '2027-01-10');
  // (21 days / 7) - 1 = 2.0
  assert.equal(weeks, 2);
  assert.equal(protocolFor(weeks), 'Pre Competition Phase');
});

console.log('\nDays Format table (all 12 weeks + 4 competition/post-comp rows):');

check('all 12 numbered weeks are present, in order, Wk 1..12', () => {
  const numbered = DAYS_TABLE.filter((r) => r.week !== null);
  assert.equal(numbered.length, 12);
  numbered.forEach((r, i) => assert.equal(r.week, i + 1));
});

check('exactly 4 fixed Competition/Post-Comp rows (week === null)', () => {
  assert.equal(competitionRows('days').length, 4);
});

check('Wk 1 row matches the sheet verbatim', () => {
  const r = rowForWeek('days', 1);
  assert.equal(r.phase, 'GPP (Base Accumulation)');
  assert.equal(r.volume, '12–14 Overs');
  assert.equal(r.gymIntensity, '65–70%');
  assert.ok(r.focus.startsWith('Anatomical adaptation'));
});

check('Wk 12 (taper) row matches the sheet verbatim', () => {
  const r = rowForWeek('days', 12);
  assert.equal(r.phase, 'Pre-Comp (Taper & Priming)');
  assert.equal(r.volume, '24–26 Overs');
  assert.equal(r.gymIntensity, '80% (Microdose)');
});

check('first Post-Comp row matches the sheet verbatim', () => {
  const rows = competitionRows('days');
  const rehab = rows.find((r) => r.phase === 'Post-Comp (Rehab & Reset)');
  assert.ok(rehab);
  assert.equal(rehab.volume, '0 Overs (Rest)');
  assert.equal(rehab.gymIntensity, 'Unloaded / Bodyweight');
});

console.log('\nT20 Format table (all 12 weeks + 4 competition/post-comp rows):');

check('all 12 numbered weeks are present, in order, Wk 1..12', () => {
  const numbered = T20_TABLE.filter((r) => r.week !== null);
  assert.equal(numbered.length, 12);
  numbered.forEach((r, i) => assert.equal(r.week, i + 1));
});

check('exactly 4 fixed Competition/Post-Comp rows (week === null)', () => {
  assert.equal(competitionRows('t20').length, 4);
});

check('Wk 1 row matches the sheet verbatim (balls AND overs both present)', () => {
  const r = rowForWeek('t20', 1);
  assert.equal(r.phase, 'GPP (Accumulation)');
  assert.ok(r.volume.includes('36 balls'));
  assert.ok(r.volume.includes('6 Overs'));
  assert.equal(r.gymIntensity, '65% 1RM');
});

check('Wk 9 (peak chronic volume) row matches the sheet verbatim', () => {
  const r = rowForWeek('t20', 9);
  assert.equal(r.phase, 'Pre-Comp (Specific Overload)');
  assert.ok(r.volume.includes('108 balls'));
  assert.ok(r.volume.includes('18 Overs'));
  assert.equal(r.gymIntensity, '55–65% 1RM / PAP');
});

check('Days and T20 tables are independent — same week number gives different rows', () => {
  const daysRow = rowForWeek('days', 7);
  const t20Row = rowForWeek('t20', 7);
  assert.notEqual(daysRow.phase, t20Row.phase);
});

// ── Routes ───────────────────────────────────────────────────────────────
console.log('\nPOST/GET /api/preparation-calendar:');

class FakeEntry {
  constructor(doc) {
    Object.assign(this, doc);
    this._id = doc._id || `fake_${++FakeEntry._seq}`;
  }
}
FakeEntry._seq = 0;
FakeEntry._store = [];

FakeEntry.create = async (doc) => {
  const clash = FakeEntry._store.find(
    (d) => String(d.athlete) === String(doc.athlete) && d.idempotencyKey === doc.idempotencyKey,
  );
  if (clash) {
    const err = new Error('E11000 duplicate key error');
    err.code = 11000;
    throw err;
  }
  const record = new FakeEntry(doc);
  FakeEntry._store.push(record);
  return record;
};
FakeEntry.findOne = async (q) =>
  FakeEntry._store.find((d) => Object.entries(q).every(([k, v]) => String(d[k]) === String(v))) || null;
FakeEntry.find = (q) => {
  let results = FakeEntry._store.filter((d) =>
    Object.entries(q).every(([k, v]) => String(d[k]) === String(v)));
  const chain = {
    sort(spec) {
      const [[field, dir]] = Object.entries(spec);
      results = [...results].sort((a, b) => dir === -1
        ? (new Date(b[field]) - new Date(a[field]))
        : (new Date(a[field]) - new Date(b[field])));
      return chain;
    },
    skip(n) { results = results.slice(n); return chain; },
    limit(n) { results = results.slice(0, n); return chain; },
    then(resolve, reject) { Promise.resolve(results).then(resolve, reject); },
  };
  return chain;
};

stub('./models/PreparationCalendarEntry', FakeEntry);
stub('./models/AppSettings', {
  cricketOnboarding: async () => ({ cricketOnboardingGateEnabled: false }),
});

const FAKE_USERS = {
  u1: { _id: 'u1', role: 'athlete', active: true, cricketProfileComplete: () => true },
  u2: { _id: 'u2', role: 'athlete', active: true, cricketProfileComplete: () => true },
};
stub('./models/User', {
  findById: (id) => ({ select: async () => FAKE_USERS[id] || null }),
});
delete require.cache[require.resolve('./middleware/auth')];
delete require.cache[require.resolve('./middleware/cricketOnboarding')];
delete require.cache[require.resolve('./routes/preparationCalendar')];

const jwt = require('jsonwebtoken');
process.env.JWT_SECRET = process.env.JWT_SECRET || 'test-secret';
const tokenFor = (userId) => jwt.sign({ id: userId }, process.env.JWT_SECRET);

const express = require('express');
const app = express();
app.use(express.json());
app.use('/api/preparation-calendar', require('./routes/preparationCalendar'));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}/api/preparation-calendar`;

async function call(method, path, { token, body } = {}) {
  const res = await fetch(`${base}${path}`, {
    method,
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  let json = null;
  try { json = await res.json(); } catch (_) { /* no body */ }
  return { status: res.status, body: json };
}

const daysPayload = (overrides = {}) => ({
  format: 'days', currentDate: '2026-11-15', tournamentStart: '2027-02-02',
  week: 10, savedAt: '2026-11-15T12:00:00.000Z', idempotencyKey: 'days-key-1',
  ...overrides,
});

(async () => {
  await check('unauthenticated request is rejected', async () => {
    const r = await call('GET', '/');
    assert.equal(r.status, 401);
  });

  await check('GET before any save returns an empty history array', async () => {
    const r = await call('GET', '/', { token: tokenFor('u1') });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body, []);
  });

  await check('POST rejects an unsupported format', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: daysPayload({ format: 'odi' }) });
    assert.equal(r.status, 400);
  });

  await check('POST rejects week out of 1-12 range', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: daysPayload({ week: 13 }) });
    assert.equal(r.status, 400);
  });

  await check('POST saves a Days entry with the frozen weeksForPreparation/protocol/row snapshot', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: daysPayload() });
    assert.equal(r.status, 201);
    assert.equal(r.body.weeksForPreparation.toFixed(2), '10.29');
    assert.equal(r.body.protocol, 'Standard Periodization (GPP + SPP)');
    assert.equal(r.body.row.phase, 'Pre-Comp (Speed-Strength)');
    assert.equal(r.body.row.volume, '34–36 Overs');
  });

  await check('a retried POST with the SAME idempotencyKey returns the existing record, not a duplicate', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: daysPayload({ week: 1 }) }); // different body, same key
    assert.equal(r.status, 200);
    assert.equal(r.body.week, 10); // original save, unaffected by the retried body
  });

  await check('a T20 save for the SAME athlete is tracked independently from the Days save', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: {
      format: 't20', currentDate: '2026-06-01', tournamentStart: '2026-06-02', week: 1,
      savedAt: '2026-06-01T12:00:00.000Z', idempotencyKey: 't20-key-1',
    } });
    assert.equal(r.status, 201);
    assert.equal(r.body.protocol, 'Tapering & Priming Protocol');
    assert.equal(r.body.row.phase, 'GPP (Accumulation)');

    const days = await call('GET', '/?format=days', { token: tokenFor('u1') });
    const t20 = await call('GET', '/?format=t20', { token: tokenFor('u1') });
    assert.equal(days.body.length, 1);
    assert.equal(t20.body.length, 1);
    assert.equal(days.body[0].format, 'days');
    assert.equal(t20.body[0].format, 't20');
  });

  await check('a second, genuinely new Days save (different idempotencyKey) adds to history without altering the first', async () => {
    await call('POST', '/', { token: tokenFor('u1'), body: daysPayload({
      week: 11, currentDate: '2026-11-20', savedAt: '2026-11-20T12:00:00.000Z', idempotencyKey: 'days-key-2',
    }) });
    const r = await call('GET', '/?format=days', { token: tokenFor('u1') });
    assert.equal(r.body.length, 2);
    assert.equal(r.body[0].idempotencyKey, 'days-key-2'); // newest first
    assert.equal(r.body[1].week, 10); // the first save is unchanged
  });

  await check('tournamentEnd before tournamentStart is accepted and stored as-is (warning is a client-side concern; never used in any formula)', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: daysPayload({
      tournamentEnd: '2025-01-01', // before both currentDate and tournamentStart
      idempotencyKey: 'days-key-3',
    }) });
    assert.equal(r.status, 201);
    assert.equal(r.body.weeksForPreparation.toFixed(2), '10.29'); // unaffected by tournamentEnd
  });

  await check('account isolation: u2 sees no history at all, even though u1 has saved Days + T20 entries', async () => {
    const r = await call('GET', '/', { token: tokenFor('u2') });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body, []);
  });

  server.close();
  console.log(`\n${passed} checks passed.`);
})();
