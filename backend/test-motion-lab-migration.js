// Verification for Step 19C.8 — the trusted, admin-only Motion Lab
// migration endpoint and its cooldown-reconciliation logic. Plain node +
// assert, matching test-motion-lab-eligibility.js's style and fakes.
// Entirely synthetic data — no real athlete records are touched; this
// never connects to a real database. Run: node test-motion-lab-migration.js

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

// ── Fake MotionLabAssessment ────────────────────────────────────────────────

class FakeAssessment {
  constructor(doc) {
    Object.assign(this, doc);
    this._id = doc._id || `asm_${++FakeAssessment._seq}`;
    this.createdAt = doc.createdAt || new Date();
  }
}
FakeAssessment._seq = 0;
FakeAssessment._store = [];
FakeAssessment._failCreateOnce = false;

// Mongoose's real create() supports both a single doc and an array-of-docs
// form (the route uses the array form specifically so it can pass
// `{session}` — the single-doc form doesn't accept an options argument).
FakeAssessment.create = async (docOrDocs, opts) => {
  const isArrayForm = Array.isArray(docOrDocs);
  const doc = isArrayForm ? docOrDocs[0] : docOrDocs;
  if (FakeAssessment._failCreateOnce) {
    FakeAssessment._failCreateOnce = false;
    throw new Error('simulated database write failure');
  }
  const clash = FakeAssessment._store.find(
    (d) => String(d.athlete) === String(doc.athlete) && d.idempotencyKey === doc.idempotencyKey);
  if (clash) { const err = new Error('E11000 duplicate key'); err.code = 11000; throw err; }
  const record = new FakeAssessment(doc);
  FakeAssessment._store.push(record);
  return isArrayForm ? [record] : record;
};
FakeAssessment.findOne = async (q) =>
  FakeAssessment._store.find((d) => Object.entries(q).every(([k, v]) => String(d[k]) === String(v))) || null;

// ── Fake MotionLabCooldown (supports $max via findOneAndUpdate) ────────────

class FakeCooldown {
  constructor(doc) { Object.assign(this, doc); }
}
FakeCooldown._store = [];
FakeCooldown._find = (athlete, tool) =>
  FakeCooldown._store.find((d) => String(d.athlete) === String(athlete) && d.tool === tool);

FakeCooldown.findOne = async ({ athlete, tool }) => FakeCooldown._find(athlete, tool) || null;

FakeCooldown.findOneAndUpdate = async (filter, update, opts = {}) => {
  const { athlete, tool } = filter;
  let doc = FakeCooldown._find(athlete, tool);
  if (!doc) {
    if (!opts.upsert) return null;
    doc = new FakeCooldown({ athlete, tool, nextEligibleAt: new Date(0) });
    FakeCooldown._store.push(doc);
  }
  if (update.$max) {
    for (const [field, value] of Object.entries(update.$max)) {
      if (!doc[field] || value > doc[field]) doc[field] = value;
    }
  }
  if (update.$set) Object.assign(doc, update.$set);
  return doc;
};

// ── Fake mongoose session (Step 19C.11 transaction safety) ─────────────────
// A faithful-enough simulation for this test's purpose: withTransaction
// snapshots both fake collections, runs the callback, and on any thrown
// error restores BOTH stores to their pre-callback state before
// rethrowing — exactly what a real MongoDB transaction abort does. This is
// what lets the "partial write" tests below actually prove the rollback
// property, not just assume it.
class FakeSession {
  async withTransaction(fn) {
    const assessmentSnapshot = FakeAssessment._store.map((d) => ({ ...d }));
    const cooldownSnapshot = FakeCooldown._store.map((d) => ({ ...d }));
    try {
      return await fn();
    } catch (err) {
      FakeAssessment._store.length = 0;
      FakeAssessment._store.push(...assessmentSnapshot.map((d) => Object.assign(Object.create(FakeAssessment.prototype), d)));
      FakeCooldown._store.length = 0;
      FakeCooldown._store.push(...cooldownSnapshot.map((d) => Object.assign(Object.create(FakeCooldown.prototype), d)));
      throw err;
    }
  }
  async endSession() {}
}
const mongoose = require('mongoose');
mongoose.startSession = async () => new FakeSession();

// ── Fake AppSettings.motionLab() ────────────────────────────────────────────

const FakeAppSettings = { motionLab: async () => ({ motionLabCooldownDays: 14 }) };

// ── Fake User (admin lookup for athleteId validation) ──────────────────────

const FAKE_USERS = {
  'athlete-A': { _id: 'athlete-A' },
  'athlete-B': { _id: 'athlete-B' },
};
// Any id other than the specific 'does-not-exist' sentinel (used by the
// "unknown athleteId" test) resolves as a real user — lets the Step
// 19C.11 transaction tests below mint their own fresh, isolated athlete
// ids per test without needing to pre-register each one individually.
const FakeUser = {
  findById: (id) => ({
    select: async () => (id === 'does-not-exist' ? null : (FAKE_USERS[id] || { _id: id })),
  }),
};

stub('./models/MotionLabAssessment', FakeAssessment);
stub('./models/MotionLabCooldown', FakeCooldown);
stub('./models/AppSettings', FakeAppSettings);
stub('./models/User', FakeUser);

// MotionLabMigrationAudit — a real write path we just want to not explode;
// captured so tests can also assert on what got logged.
const auditLog = [];
stub('./models/MotionLabMigrationAudit', { create: async (doc) => { auditLog.push(doc); return doc; } });

delete require.cache[require.resolve('./routes/motionLabMigration')];

// ── Harness: real Express app, admin vs non-admin auth simulated directly ──
// (requireAdmin itself is a one-line role check already covered by the
// existing admin test suite — these tests exercise the ROUTE behind it.)

const express = require('express');
const adminApp = express();
adminApp.use(express.json());
adminApp.use((req, res, next) => { req.user = { _id: 'admin-1', role: 'admin' }; next(); });
adminApp.use(require('./routes/motionLabMigration'));
const adminServer = adminApp.listen(0);
const adminBase = `http://localhost:${adminServer.address().port}`;

// A second app instance simulating a non-admin caller reaching the same
// route code directly (standing in for "requireAdmin would have rejected
// this before it got here" — see tests 14/15).
const { authenticate, requireAdmin } = require('./middleware/auth');
const jwt = require('jsonwebtoken');
process.env.JWT_SECRET = process.env.JWT_SECRET || 'test-secret';
stub('./models/User', {
  ...FakeUser,
  findById: (id) => ({
    select: async () => {
      if (id === 'athlete-A') return { ...FAKE_USERS['athlete-A'], role: 'athlete', active: true };
      if (id === 'athlete-B') return { ...FAKE_USERS['athlete-B'], role: 'athlete', active: true };
      if (id === 'standard-athlete') return { _id: 'standard-athlete', role: 'athlete', active: true };
      return null;
    },
  }),
});
delete require.cache[require.resolve('./middleware/auth')];
delete require.cache[require.resolve('./routes/motionLabMigration')];
const guardedApp = express();
guardedApp.use(express.json());
guardedApp.use('/admin/motion-lab', (() => {
  const r = express.Router();
  r.use(require('./middleware/auth').authenticate, require('./middleware/auth').requireAdmin);
  r.use(require('./routes/motionLabMigration'));
  return r;
})());
const guardedServer = guardedApp.listen(0);
const guardedBase = `http://localhost:${guardedServer.address().port}`;
const tokenFor = (id) => jwt.sign({ id }, process.env.JWT_SECRET);

async function call(method, path, body) {
  const res = await fetch(`${adminBase}${path}`, {
    method, headers: { 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  return { status: res.status, body: await res.json().catch(() => null) };
}

async function callGuarded(path, body, token) {
  const res = await fetch(`${guardedBase}${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: JSON.stringify(body),
  });
  return { status: res.status, body: await res.json().catch(() => null) };
}

const rec = (overrides = {}) => ({
  tool: 'posture',
  assessedAt: new Date(Date.now() - 2 * 86400000).toISOString(), // 2 days ago
  idempotencyKey: `legacy-key-${Math.random().toString(36).slice(2)}`,
  results: { mode: 'frontal', results: [{ label: 'x', value: '1', detail: 'y' }] },
  ...overrides,
});

(async () => {
  console.log('Validation and ownership:');

  await check('a missing/unverified athleteId is rejected outright (no ownership evidence, no migration)', async () => {
    const r = await call('POST', '/migrate', { records: [rec()] });
    assert.equal(r.status, 400);
  });

  await check('an athleteId that does not resolve to a real user is rejected', async () => {
    const r = await call('POST', '/migrate', { athleteId: 'does-not-exist', records: [rec()] });
    assert.equal(r.status, 404);
  });

  await check('a batch larger than the bound is rejected outright', async () => {
    const records = Array.from({ length: 51 }, () => rec());
    const r = await call('POST', '/migrate', { athleteId: 'athlete-A', records });
    assert.equal(r.status, 400);
  });

  console.log('Cooldown reconciliation:');

  await check('an active historical cooldown (recent record) sets a future gate', async () => {
    const r = await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({ tool: 'running', results: {
      trunkLean: 8, kneeDrive: 61, hipDrop: 3, armSwing: 42, headPosition: 1, footStrike: 'left', cadence: 170, overallScore: 75,
    } })] });
    assert.equal(r.body.results[0].outcome, 'created');
    assert.ok(new Date(r.body.results[0].cooldownGateSetTo) > new Date());
  });

  await check('an expired historical cooldown (old record) sets a past gate — athlete reads as eligible now', async () => {
    const r = await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({
      tool: 'bowling', assessedAt: new Date(Date.now() - 20 * 86400000).toISOString(),
      results: { type: 'fast', trunkLean: 1, armArc: 1, frontKnee: 1, headPosition: 1, bodyTilt: 1 },
    })] });
    assert.equal(r.body.results[0].outcome, 'created');
    assert.ok(new Date(r.body.results[0].cooldownGateSetTo) < new Date());
  });

  await check("a newer existing server cooldown is never reduced by an older historical import", async () => {
    const farFuture = new Date(Date.now() + 13 * 86400000);
    await FakeCooldown.findOneAndUpdate(
      { athlete: 'athlete-B', tool: 'posture' },
      { $max: { nextEligibleAt: farFuture } }, { upsert: true, new: true },
    );
    const r = await call('POST', '/migrate', { athleteId: 'athlete-B', records: [rec({
      assessedAt: new Date(Date.now() - 100 * 86400000).toISOString(), // long-expired historical date
    })] });
    assert.equal(r.body.results[0].outcome, 'created');
    assert.equal(new Date(r.body.results[0].cooldownGateSetTo).getTime(), farFuture.getTime(),
      'the newer, legitimate gate must be preserved, not pulled backward');
  });

  console.log('Timestamp validation:');

  await check('a future assessedAt is rejected, not accepted as a live submission in disguise', async () => {
    const r = await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({
      tool: 'running', assessedAt: new Date(Date.now() + 86400000).toISOString(),
      results: { trunkLean: 1, kneeDrive: 1, hipDrop: 1, armSwing: 1, headPosition: 1, footStrike: 'left', cadence: 1, overallScore: 1 },
    })] });
    assert.equal(r.body.results[0].outcome, 'rejected');
  });

  await check('an unparsable assessedAt is rejected', async () => {
    const r = await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({ assessedAt: 'not-a-date' })] });
    assert.equal(r.body.results[0].outcome, 'rejected');
  });

  await check('an implausibly ancient assessedAt is rejected', async () => {
    const r = await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({
      assessedAt: new Date(Date.now() - 10 * 365 * 86400000).toISOString(),
    })] });
    assert.equal(r.body.results[0].outcome, 'rejected');
  });

  console.log('Idempotency, duplicates, conflicts:');

  await check('an exact retry of an already-migrated record is a duplicate, not a second record', async () => {
    const key = `retry-key-${Math.random()}`;
    const body = { athleteId: 'athlete-A', records: [rec({ idempotencyKey: key })] };
    const first = await call('POST', '/migrate', body);
    assert.equal(first.body.results[0].outcome, 'created');
    const second = await call('POST', '/migrate', body);
    assert.equal(second.body.results[0].outcome, 'duplicate');
    assert.equal(FakeAssessment._store.filter((d) => d.idempotencyKey === key).length, 1);
  });

  await check('reusing a key with a different payload is a conflict', async () => {
    const key = `conflict-key-${Math.random()}`;
    await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({ idempotencyKey: key })] });
    const r = await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({
      idempotencyKey: key, results: { mode: 'sagittal', results: [{ label: 'different', value: '2', detail: 'z' }] },
    })] });
    assert.equal(r.body.results[0].outcome, 'conflict');
  });

  console.log('Batch and concurrency:');

  await check('a partial batch failure reports each record independently', async () => {
    const good = rec({ tool: 'bowling', results: { type: 'spin', trunkLean: 1, armArc: 1, frontKnee: 1, headPosition: 1, bodyTilt: 1 } });
    const bad = rec({ tool: 'unsupported-tool' });
    const r = await call('POST', '/migrate', { athleteId: 'athlete-A', records: [good, bad] });
    assert.equal(r.body.results.length, 2);
    assert.equal(r.body.results[0].outcome, 'created');
    assert.equal(r.body.results[1].outcome, 'rejected');
  });

  await check('two concurrent migration attempts for the identical record never both succeed as "created"', async () => {
    const key = `concurrent-key-${Math.random()}`;
    const body = { athleteId: 'athlete-A', records: [rec({ idempotencyKey: key })] };
    const [a, b] = await Promise.all([call('POST', '/migrate', body), call('POST', '/migrate', body)]);
    const outcomes = [a.body.results[0].outcome, b.body.results[0].outcome];
    assert.equal(outcomes.filter((o) => o === 'created').length, 1);
    assert.equal(FakeAssessment._store.filter((d) => d.idempotencyKey === key).length, 1);
  });

  await check('$max cooldown reconciliation is safe regardless of write order (concurrent live + migration)', async () => {
    // Directly exercises the primitive the route relies on: whichever of
    // two different target values is applied SECOND, the stored value
    // always ends up as the maximum of the two, independent of order.
    const athlete = 'order-test-athlete';
    const tool = 'posture';
    const earlier = new Date(Date.now() + 5 * 86400000);
    const later = new Date(Date.now() + 12 * 86400000);

    await FakeCooldown.findOneAndUpdate({ athlete, tool }, { $max: { nextEligibleAt: earlier } }, { upsert: true, new: true });
    await FakeCooldown.findOneAndUpdate({ athlete, tool }, { $max: { nextEligibleAt: later } }, { upsert: true, new: true });
    assert.equal(FakeCooldown._find(athlete, tool).nextEligibleAt.getTime(), later.getTime());

    const athlete2 = 'order-test-athlete-2';
    await FakeCooldown.findOneAndUpdate({ athlete: athlete2, tool }, { $max: { nextEligibleAt: later } }, { upsert: true, new: true });
    await FakeCooldown.findOneAndUpdate({ athlete: athlete2, tool }, { $max: { nextEligibleAt: earlier } }, { upsert: true, new: true });
    assert.equal(FakeCooldown._find(athlete2, tool).nextEligibleAt.getTime(), later.getTime(),
      'applying the SMALLER target second must not reduce the stored value');
  });

  console.log('Authorisation boundary:');

  await check('a standard athlete token is rejected before reaching the migration logic at all', async () => {
    const r = await callGuarded('/admin/motion-lab/migrate', { athleteId: 'athlete-A', records: [rec()] }, tokenFor('standard-athlete'));
    assert.equal(r.status, 403);
  });

  await check('an unauthenticated request (no token) is rejected', async () => {
    const r = await callGuarded('/admin/motion-lab/migrate', { athleteId: 'athlete-A', records: [rec()] }, null);
    assert.equal(r.status, 401);
  });

  console.log('Cross-account isolation and rollback safety:');

  await check("migrating athlete A's history never touches athlete B's assessments or cooldown", async () => {
    const beforeB = FakeCooldown._find('athlete-B', 'running');
    await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({
      tool: 'running', idempotencyKey: `isolation-key-${Math.random()}`,
      results: { trunkLean: 1, kneeDrive: 1, hipDrop: 1, armSwing: 1, headPosition: 1, footStrike: 'left', cadence: 1, overallScore: 1 },
    })] });
    const afterB = FakeCooldown._find('athlete-B', 'running');
    assert.deepEqual(beforeB, afterB);
  });

  await check('Step 19C.11: a failed first-use assessment write fully rolls back the cooldown gate too (no orphaned lock)', async () => {
    const athleteId = `rollback-first-use-${Math.random()}`;
    FakeAssessment._failCreateOnce = true;
    const key = `rollback-key-${Math.random()}`;
    const r = await call('POST', '/migrate', { athleteId, records: [rec({ idempotencyKey: key,
      tool: 'bowling', results: { type: 'fast', trunkLean: 1, armArc: 1, frontKnee: 1, headPosition: 1, bodyTilt: 1 },
    })] });
    assert.equal(r.body.results[0].outcome, 'rejected');
    assert.equal(FakeAssessment._store.some((d) => d.idempotencyKey === key), false, 'no orphaned assessment record');
    assert.equal(FakeCooldown._find(athleteId, 'bowling'), undefined,
      'no orphaned cooldown gate either — an athlete must never be locked out with zero evidence why');
  });

  await check('Step 19C.11: a failed assessment write on a PRE-EXISTING gate restores it to its prior value, not just removes it', async () => {
    const athleteId = `rollback-existing-gate-${Math.random()}`;
    const priorTarget = new Date(Date.now() + 9 * 86400000);
    await FakeCooldown.findOneAndUpdate(
      { athlete: athleteId, tool: 'posture' }, { $max: { nextEligibleAt: priorTarget } }, { upsert: true, new: true },
    );
    FakeAssessment._failCreateOnce = true;
    const key = `rollback-existing-key-${Math.random()}`;
    await call('POST', '/migrate', { athleteId, records: [rec({ idempotencyKey: key, tool: 'posture' })] });
    const gate = FakeCooldown._find(athleteId, 'posture');
    assert.ok(gate, 'the pre-existing gate document itself must still exist');
    assert.equal(gate.nextEligibleAt.getTime(), priorTarget.getTime(),
      'restored exactly to its value before this failed attempt touched it');
  });

  await check('Step 19C.11: a repeated migration attempt after a rolled-back failure succeeds cleanly (recovery)', async () => {
    const athleteId = `recovery-${Math.random()}`;
    const key = `recovery-key-${Math.random()}`;
    const body = { athleteId, records: [rec({ idempotencyKey: key, tool: 'running',
      results: { trunkLean: 1, kneeDrive: 1, hipDrop: 1, armSwing: 1, headPosition: 1, footStrike: 'left', cadence: 1, overallScore: 1 } })] };

    FakeAssessment._failCreateOnce = true;
    const failed = await call('POST', '/migrate', body);
    assert.equal(failed.body.results[0].outcome, 'rejected');
    assert.equal(FakeCooldown._find(athleteId, 'running'), undefined, 'cleanly rolled back, nothing left to clean up');

    const retried = await call('POST', '/migrate', body); // identical record, same idempotencyKey, no failure injected this time
    assert.equal(retried.body.results[0].outcome, 'created');
    assert.ok(FakeCooldown._find(athleteId, 'running'), 'the retry succeeded fully, this time');
  });

  await check('Step 19C.11: a concurrent live-style gate advance is never lost by a failed migration\'s rollback', async () => {
    // Simulates: migration begins advancing the gate inside its
    // transaction, but before it fails, imagine a DIFFERENT, already-
    // committed, legitimate advance exists for this athlete+tool (e.g. a
    // real live submission that landed moments earlier). The rollback
    // must restore to THAT value, never to some earlier, stale one.
    const athleteId = `concurrent-rollback-${Math.random()}`;
    const liveTarget = new Date(Date.now() + 13 * 86400000); // e.g. a real live submission moments earlier
    await FakeCooldown.findOneAndUpdate(
      { athlete: athleteId, tool: 'posture' }, { $max: { nextEligibleAt: liveTarget } }, { upsert: true, new: true },
    );
    FakeAssessment._failCreateOnce = true;
    // assessedAt ≈ now, so this migration's OWN target (assessedAt + 14
    // days) is unambiguously a full day GREATER than liveTarget (now + 13
    // days) — $max genuinely advances the stored value during the
    // transaction, which is what makes the rollback below meaningful,
    // not a no-op.
    await call('POST', '/migrate', { athleteId, records: [rec({ idempotencyKey: `cr-${Math.random()}`, tool: 'posture',
      assessedAt: new Date(Date.now() - 1000).toISOString() })] });
    const gate = FakeCooldown._find(athleteId, 'posture');
    assert.equal(gate.nextEligibleAt.getTime(), liveTarget.getTime(), 'the real, newer gate survives the failed migration attempt untouched');
  });

  console.log('Audit trail:');

  await check('every attempt, successful or not, is recorded in the audit log', async () => {
    const before = auditLog.length;
    await call('POST', '/migrate', { athleteId: 'athlete-A', records: [rec({ tool: 'nonsense' })] });
    assert.equal(auditLog.length, before + 1);
    assert.equal(auditLog[auditLog.length - 1].outcome, 'rejected');
  });

  adminServer.close();
  guardedServer.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
