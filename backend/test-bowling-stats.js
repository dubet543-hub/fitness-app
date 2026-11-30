// Verification for the Dashboard Bowling Statistics endpoint
// (GET /api/sessions/bowling-stats) — date-range filtering, overs
// conversion (cricket notation, not decimal sixths), account isolation,
// and that a session only counts once regardless of how many bowling
// components it has. Plain node + assert, matching this backend's other
// test files' style. No real database connection: TrainingSession is
// stubbed with an in-memory fake whose .aggregate() replicates exactly
// the pipeline this route issues — not a general Mongo emulator.
// Run: node test-bowling-stats.js

const assert = require('assert');

let passed = 0;
function check(label, fn) {
  const run = async () => {
    try {
      await fn();
      passed++;
      console.log('  ✓', label);
    } catch (e) {
      console.error('  ✗', label, '\n   ', e.message);
      process.exitCode = 1;
    }
  };
  return run();
}

function stub(relPath, exports) {
  const full = require.resolve(relPath);
  delete require.cache[full];
  require.cache[full] = { id: full, filename: full, loaded: true, exports };
}

process.env.JWT_SECRET = process.env.JWT_SECRET || 'test-secret';

class FakeTrainingSession {
  constructor(doc) { Object.assign(this, doc); }
}
FakeTrainingSession._store = [];

// Replicates exactly the one pipeline shape routes/sessions.js's
// /bowling-stats issues: a $match on athlete/date/hasSkill/$or(skillTypes
// or skillSubTypes matching a case-insensitive /^bowling$/ regex), then a
// $group summing ballsBowled+subBallsBowled and counting documents.
FakeTrainingSession.aggregate = async (pipeline) => {
  const match = pipeline[0].$match;
  const bowlingRegex = /^bowling$/i;
  const matches = FakeTrainingSession._store.filter((d) => {
    if (String(d.athlete) !== String(match.athlete)) return false;
    if (d.date < match.date.$gte || d.date > match.date.$lte) return false;
    if (match.hasSkill !== undefined && d.hasSkill !== match.hasSkill) return false;
    const inMain = (d.skillTypes || []).some((t) => bowlingRegex.test(t));
    const inSub = (d.skillSubTypes || []).some((t) => bowlingRegex.test(t));
    return inMain || inSub;
  });
  if (matches.length === 0) return [];
  const totalBalls = matches.reduce((sum, d) => sum + (d.ballsBowled || 0) + (d.subBallsBowled || 0), 0);
  return [{ _id: null, totalBalls, sessionCount: matches.length }];
};

stub('./models/TrainingSession', FakeTrainingSession);
stub('./middleware/entitlements', { requireFeature: () => (req, res, next) => next() });
// Gate off — this file isn't testing Step 22's onboarding gate, so keep
// middleware/cricketOnboarding.js's check a no-op (its real default).
stub('./models/AppSettings', { cricketOnboarding: async () => ({ cricketOnboardingGateEnabled: false }) });

class FakeUser {
  constructor(doc) { Object.assign(this, doc); }
}
FakeUser.findById = (id) => {
  const resolve = async () => FakeUser._store?.find((u) => u._id === id) || null;
  return { select: () => resolve(), then: (res, rej) => resolve().then(res, rej) };
};
FakeUser._store = [{ _id: 'athlete1', active: true, tokenVersion: 0 }, { _id: 'athlete2', active: true, tokenVersion: 0 }];
stub('./models/User', FakeUser);

delete require.cache[require.resolve('./middleware/auth')];
delete require.cache[require.resolve('./routes/sessions')];
const sessionsRoutes = require('./routes/sessions');

const jwt = require('jsonwebtoken');
const express = require('express');
const app = express();
app.use(express.json());
app.use('/', sessionsRoutes);
const server = app.listen(0);
const base = `http://localhost:${server.address().port}`;

const tokenFor = (id) => jwt.sign({ id, tokenVersion: 0 }, process.env.JWT_SECRET);
const get = async (params, athlete = 'athlete1') => {
  const qs = new URLSearchParams(params).toString();
  const res = await fetch(`${base}/bowling-stats?${qs}`, {
    headers: { Authorization: `Bearer ${tokenFor(athlete)}` },
  });
  return { status: res.status, body: await res.json() };
};

function session({ athlete = 'athlete1', date, skillTypes = [], skillSubTypes = [], ballsBowled, subBallsBowled }) {
  return new FakeTrainingSession({
    athlete, date: new Date(date), hasSkill: true, skillTypes, skillSubTypes, ballsBowled, subBallsBowled,
  });
}

(async () => {
  console.log('Validation:');

  await check('missing from/to is a 400, not a 500', async () => {
    const r = await get({});
    assert.equal(r.status, 400);
  });

  await check('to before from is rejected', async () => {
    const r = await get({ from: '2026-11-10T00:00:00.000Z', to: '2026-11-01T00:00:00.000Z' });
    assert.equal(r.status, 400);
  });

  await check('an unparsable date is rejected, not silently treated as epoch', async () => {
    const r = await get({ from: 'not-a-date', to: '2026-11-10T00:00:00.000Z' });
    assert.equal(r.status, 400);
  });

  console.log('Overs conversion (cricket notation, not decimal sixths):');

  await check('25 balls = 4.1 overs, not 4.17', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-05', skillTypes: ['bowling'], ballsBowled: 25 }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.body.totalBalls, 25);
    assert.equal(r.body.oversDisplay, '4.1');
  });

  await check('36 balls = 6.0 overs', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-05', skillTypes: ['bowling'], ballsBowled: 36 }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.body.oversDisplay, '6.0');
  });

  await check('43 balls = 7.1 overs', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-05', skillTypes: ['bowling'], ballsBowled: 43 }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.body.oversDisplay, '7.1');
  });

  console.log('Date range filtering (inclusive boundaries):');

  await check('a session exactly on the "to" instant is included (inclusive upper bound)', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-10T23:59:59.999Z', skillTypes: ['bowling'], ballsBowled: 10 }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-10T23:59:59.999Z' });
    assert.equal(r.body.totalBalls, 10);
  });

  await check('a session outside the range is excluded', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-15', skillTypes: ['bowling'], ballsBowled: 99 }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-10T23:59:59.999Z' });
    assert.equal(r.body.totalBalls, 0);
    assert.equal(r.body.sessionCount, 0);
  });

  console.log('Session counting and ball summing:');

  await check('a session with bowling in BOTH main and sub is counted once, balls summed from both', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-05', skillTypes: ['bowling'], skillSubTypes: ['bowling'], ballsBowled: 12, subBallsBowled: 8 }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.body.sessionCount, 1, 'one document, one session, regardless of two bowling components');
    assert.equal(r.body.totalBalls, 20);
  });

  await check('non-bowling skill sessions (e.g. batting) are excluded entirely', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-05', skillTypes: ['batting'], ballsBowled: undefined }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.body.sessionCount, 0);
  });

  await check('a missing ball count on an otherwise-qualifying bowling session contributes 0, never invented', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-05', skillTypes: ['bowling'], ballsBowled: undefined }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.body.sessionCount, 1, 'still a real bowling session, just with an unknown ball count');
    assert.equal(r.body.totalBalls, 0);
  });

  await check('legacy capitalised "Bowling" (seed-data convention) matches case-insensitively', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-05', skillTypes: ['Bowling'], ballsBowled: 15 }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.body.totalBalls, 15);
  });

  await check('multiple bowling sessions in range sum correctly and are each counted', async () => {
    FakeTrainingSession._store = [
      session({ date: '2026-11-02', skillTypes: ['bowling'], ballsBowled: 18 }),
      session({ date: '2026-11-08', skillTypes: ['bowling'], ballsBowled: 24 }),
    ];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.body.totalBalls, 42);
    assert.equal(r.body.sessionCount, 2);
  });

  await check('no bowling sessions in range → zeros, not an error', async () => {
    FakeTrainingSession._store = [];
    const r = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' });
    assert.equal(r.status, 200);
    assert.equal(r.body.totalBalls, 0);
    assert.equal(r.body.sessionCount, 0);
    assert.equal(r.body.oversDisplay, '0.0');
  });

  console.log('Account isolation:');

  await check('one athlete never sees another athlete\'s bowling sessions', async () => {
    FakeTrainingSession._store = [
      session({ athlete: 'athlete1', date: '2026-11-05', skillTypes: ['bowling'], ballsBowled: 30 }),
      session({ athlete: 'athlete2', date: '2026-11-05', skillTypes: ['bowling'], ballsBowled: 99 }),
    ];
    const r1 = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' }, 'athlete1');
    assert.equal(r1.body.totalBalls, 30);
    const r2 = await get({ from: '2026-11-01T00:00:00.000Z', to: '2026-11-30T23:59:59.999Z' }, 'athlete2');
    assert.equal(r2.body.totalBalls, 99);
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
