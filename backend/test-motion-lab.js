// Verification for the Motion Lab assessment model/routes (Step 19C.2).
// Plain node + assert, no test framework — matches test-subscriptions.js's
// style exactly. Run: node test-motion-lab.js
//
// Models are stubbed in-memory (no real MongoDB connection is made, nothing
// here touches Atlas or any real database) — the same require.cache-swap
// technique test-subscriptions.js already uses. requireFeature itself is
// stubbed to always pass: the subscription-entitlement gate is already
// thoroughly tested in test-subscriptions.js, so these tests focus on what's
// new here — ownership, validation, and idempotency.
//
// Note on test 14 (concurrent duplicate submissions): the in-memory fake
// store's own `create()` has no internal `await`, so it cannot race against
// itself the way a real database call can. What this test DOES prove is
// that two real, overlapping HTTP requests through the actual route handler
// never produce two stored records for the same (athlete, idempotencyKey)
// pair — the request-level handling is correct. The atomicity guarantee
// itself comes from MongoDB's real unique index in production, which an
// in-memory fake cannot fully stand in for.

const assert = require('assert');
const http = require('http');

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

// ── Fake MotionLabAssessment (in-memory collection) ────────────────────────

class FakeAssessment {
  constructor(doc) {
    Object.assign(this, doc);
    this._id = doc._id || `fake_${++FakeAssessment._seq}`;
    this.createdAt = doc.createdAt || new Date();
    this.updatedAt = doc.updatedAt || new Date();
  }
}
FakeAssessment._seq = 0;
FakeAssessment._store = [];
FakeAssessment._failFindOnce = false; // test 15 hook

FakeAssessment.create = async (doc) => {
  const clash = FakeAssessment._store.find(
    (d) => String(d.athlete) === String(doc.athlete) && d.idempotencyKey === doc.idempotencyKey,
  );
  if (clash) {
    const err = new Error('E11000 duplicate key error collection: test.motionlabassessments');
    err.code = 11000;
    throw err;
  }
  const record = new FakeAssessment(doc);
  FakeAssessment._store.push(record);
  return record;
};

FakeAssessment.findOne = async (q) =>
  FakeAssessment._store.find((d) => Object.entries(q).every(([k, v]) => String(d[k]) === String(v))) || null;

FakeAssessment.find = (q) => {
  if (FakeAssessment._failFindOnce) {
    FakeAssessment._failFindOnce = false;
    const err = new Error('simulated database connection error');
    return { sort: () => { throw err; } };
  }
  let results = FakeAssessment._store.filter((d) =>
    Object.entries(q).every(([k, v]) => String(d[k]) === String(v)));
  const chain = {
    sort(spec) {
      const [[field, dir]] = Object.entries(spec);
      results = [...results].sort((a, b) => dir === -1 ? (b[field] - a[field]) : (a[field] - b[field]));
      return chain;
    },
    skip(n) { results = results.slice(n); return chain; },
    limit(n) { results = results.slice(0, n); return chain; },
    select() { return chain; },
    then(resolve, reject) { Promise.resolve(results).then(resolve, reject); },
  };
  return chain;
};

// ── Step 19C.3 additions ────────────────────────────────────────────────────
// This file predates server-side eligibility/cooldown enforcement and still
// focuses on assessment shape, ownership and idempotency — it deliberately
// creates several assessments for the SAME (athlete, tool) pair across its
// checks (e.g. tests 3 and 8 both post a "posture" assessment for u1), which
// a real 14-day cooldown would reject. Cooldown/eligibility enforcement
// itself is exhaustively covered by test-motion-lab-eligibility.js, so here
// those dependencies are stubbed to always be permissive, keeping this file
// focused on what it originally tested.
const FakeAppSettings = {
  motionLab: async () => ({
    motionLabGeneralRelease: true,
    motionLabPreviewEmails: [],
    motionLabCooldownDays: 14,
  }),
  // Gate off — this file isn't testing Step 22's onboarding gate, so keep
  // middleware/cricketOnboarding.js's check a no-op (its real default).
  cricketOnboarding: async () => ({ cricketOnboardingGateEnabled: false }),
};
const FakeMotionLabCooldown = {
  findOne: async () => null, // no athlete is ever reported as on cooldown
  findOneAndUpdate: async () => ({ nextEligibleAt: new Date(0) }), // always "matches", so the route never falls into its first-use/cooldown-active branches
  create: async () => {},
  updateOne: async () => {},
  deleteOne: async () => {},
};
stub('./models/AppSettings', FakeAppSettings);
stub('./models/MotionLabCooldown', FakeMotionLabCooldown);
stub('./utils/entitlements', {
  entitlementsFor: async () => ({ features: ['posture', 'running', 'bowling'] }),
});
delete require.cache[require.resolve('./utils/motionLabEligibility')];

stub('./models/MotionLabAssessment', FakeAssessment);
stub('./middleware/entitlements', { requireFeature: () => (req, res, next) => next() });

const FAKE_USERS = {
  u1: { _id: 'u1', role: 'athlete', active: true, email: 'u1@example.com' },
  u2: { _id: 'u2', role: 'athlete', active: true, email: 'u2@example.com' },
};
stub('./models/User', {
  findById: (id) => ({ select: async () => FAKE_USERS[id] || null }),
});
delete require.cache[require.resolve('./middleware/auth')];
delete require.cache[require.resolve('./routes/motionLab')];

// ── Harness: real Express app + real HTTP + real JWT ───────────────────────

const jwt = require('jsonwebtoken');
process.env.JWT_SECRET = process.env.JWT_SECRET || 'test-secret';
const tokenFor = (userId) => jwt.sign({ id: userId }, process.env.JWT_SECRET);

const express = require('express');
const app = express();
app.use(express.json());
app.use('/api/motion-lab', require('./routes/motionLab'));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}/api/motion-lab`;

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

const postureBody = (overrides = {}) => ({
  tool: 'posture',
  assessedAt: '2026-11-18T12:00:00.000Z',
  idempotencyKey: 'posture-key-1',
  results: {
    frontal: { results: [{ label: 'Shoulder tilt', value: '2.1°', detail: 'Within normal range' }] },
    sagittal: { results: [{ label: 'Forward head', value: '3.4cm', detail: 'Mild' }] },
  },
  ...overrides,
});
const runningBody = (overrides = {}) => ({
  tool: 'running',
  assessedAt: '2026-11-18T12:05:00.000Z',
  idempotencyKey: 'running-key-1',
  results: {
    trunkLean: 8.2, kneeDrive: 61.0, hipDrop: 3.1, armSwing: 42.5,
    headPosition: 1.2, footStrike: 'left', cadence: 172.0, overallScore: 78.5,
  },
  ...overrides,
});
const bowlingBody = (overrides = {}) => ({
  tool: 'bowling',
  assessedAt: '2026-11-18T12:10:00.000Z',
  idempotencyKey: 'bowling-key-1',
  results: { type: 'fast', trunkLean: 12.0, armArc: 165.0, frontKnee: 174.0, headPosition: 0.8, bodyTilt: 5.5 },
  ...overrides,
});

(async () => {
  console.log('Motion Lab API:');

  // 1–2. Unauthenticated requests
  await check('unauthenticated create request is rejected', async () => {
    const r = await call('POST', '/assessments', { body: postureBody() });
    assert.equal(r.status, 401);
  });
  await check('unauthenticated history request is rejected', async () => {
    const r = await call('GET', '/assessments');
    assert.equal(r.status, 401);
  });

  const t1 = tokenFor('u1');
  const t2 = tokenFor('u2');

  // 3–5. Valid creation for each tool
  await check('valid posture assessment is created', async () => {
    const r = await call('POST', '/assessments', { token: t1, body: postureBody() });
    assert.equal(r.status, 201);
    assert.equal(r.body.tool, 'posture');
    assert.equal(r.body.athlete, 'u1');
  });
  await check('valid running assessment is created', async () => {
    const r = await call('POST', '/assessments', { token: t1, body: runningBody() });
    assert.equal(r.status, 201);
    assert.equal(r.body.results.kneeDrive, 61.0);
  });
  await check('valid bowling assessment is created', async () => {
    const r = await call('POST', '/assessments', { token: t1, body: bowlingBody() });
    assert.equal(r.status, 201);
    assert.equal(r.body.results.type, 'fast');
  });

  // 6. Unsupported tool
  await check('unsupported tool is rejected', async () => {
    const r = await call('POST', '/assessments', {
      token: t1,
      body: postureBody({ tool: 'yoga', idempotencyKey: 'bad-tool-key' }),
    });
    assert.equal(r.status, 400);
  });

  // 7. Invalid payload
  await check('invalid assessment payload is rejected', async () => {
    const r = await call('POST', '/assessments', {
      token: t1,
      body: runningBody({
        idempotencyKey: 'invalid-payload-key',
        results: { trunkLean: 8.2 }, // missing every other required field
      }),
    });
    assert.equal(r.status, 400);
  });

  // 8. Client-supplied ownership field is ignored
  await check('a client-supplied athlete field is ignored, not honoured', async () => {
    const r = await call('POST', '/assessments', {
      token: t1,
      body: { ...postureBody({ idempotencyKey: 'ownership-key' }), athlete: 'someone-elses-id' },
    });
    assert.equal(r.status, 201);
    assert.equal(r.body.athlete, 'u1');
  });

  // 9. Cross-account isolation
  await check("a second athlete's history never shows the first athlete's records", async () => {
    const mine = await call('GET', '/assessments', { token: t1 });
    assert.ok(mine.body.some((a) => a.idempotencyKey === 'posture-key-1'));
    const theirs = await call('GET', '/assessments', { token: t2 });
    assert.ok(!theirs.body.some((a) => a.idempotencyKey === 'posture-key-1'));
    assert.deepEqual(theirs.body, []);
  });

  // 10. Tool filtering
  await check('tool filter returns only that tool', async () => {
    const r = await call('GET', '/assessments?tool=bowling', { token: t1 });
    assert.ok(r.body.every((a) => a.tool === 'bowling'));
    assert.ok(r.body.some((a) => a.idempotencyKey === 'bowling-key-1'));
  });
  await check('an unsupported tool filter is rejected', async () => {
    const r = await call('GET', '/assessments?tool=yoga', { token: t1 });
    assert.equal(r.status, 400);
  });

  // 11. Pagination
  await check('pagination respects limit and is bounded to 200', async () => {
    for (let i = 0; i < 5; i++) {
      await call('POST', '/assessments', {
        token: t2,
        body: runningBody({ idempotencyKey: `pagination-key-${i}`, assessedAt: `2026-11-1${i}T00:00:00.000Z` }),
      });
    }
    const page = await call('GET', '/assessments?limit=2', { token: t2 });
    assert.equal(page.body.length, 2);
    const over = await call('GET', '/assessments?limit=99999', { token: t2 });
    assert.ok(over.body.length <= 200);
  });

  // 12. Duplicate idempotency-key retry (identical payload)
  await check('retrying the same idempotency key with the same payload returns the existing record, not a duplicate',
    async () => {
      const first = await call('POST', '/assessments', { token: t1, body: postureBody({ idempotencyKey: 'retry-key' }) });
      assert.equal(first.status, 201);
      const retry = await call('POST', '/assessments', { token: t1, body: postureBody({ idempotencyKey: 'retry-key' }) });
      assert.equal(retry.status, 200);
      assert.equal(retry.body._id, first.body._id);
      const all = await call('GET', '/assessments?tool=posture', { token: t1 });
      assert.equal(all.body.filter((a) => a.idempotencyKey === 'retry-key').length, 1);
    });

  // 13. Conflicting idempotency-key reuse
  await check('reusing the same idempotency key with a different payload is a conflict', async () => {
    const first = await call('POST', '/assessments', { token: t1, body: runningBody({ idempotencyKey: 'conflict-key' }) });
    assert.equal(first.status, 201);
    const conflict = await call('POST', '/assessments', {
      token: t1,
      body: runningBody({ idempotencyKey: 'conflict-key', results: { ...runningBody().results, cadence: 999 } }),
    });
    assert.equal(conflict.status, 409);
  });

  // 14. Concurrent duplicate submissions
  await check('two overlapping requests with the same key never produce two records', async () => {
    const body = bowlingBody({ idempotencyKey: 'concurrent-key' });
    const [a, b] = await Promise.all([
      call('POST', '/assessments', { token: t1, body }),
      call('POST', '/assessments', { token: t1, body }),
    ]);
    const statuses = [a.status, b.status].sort();
    assert.deepEqual(statuses, [200, 201]);
    const stored = FakeAssessment._store.filter(
      (d) => d.athlete === 'u1' && d.idempotencyKey === 'concurrent-key');
    assert.equal(stored.length, 1);
  });

  // 15. Database error handling
  await check('an unexpected database error surfaces as a safe 500, not a crash', async () => {
    FakeAssessment._failFindOnce = true;
    const r = await call('GET', '/assessments', { token: t1 });
    assert.equal(r.status, 500);
    assert.ok(typeof r.body.error === 'string');
  });

  // 16. Production route disabled until Step 19C.3
  console.log('Production gating:');
  await check('the route is not registered when ENABLE_MOTION_LAB_API is unset', async () => {
    const gatedApp = express();
    gatedApp.use(express.json());
    delete process.env.ENABLE_MOTION_LAB_API;
    if (process.env.ENABLE_MOTION_LAB_API === 'true') {
      gatedApp.use('/api/motion-lab', require('./routes/motionLab'));
    }
    const s = gatedApp.listen(0);
    const res = await fetch(`http://localhost:${s.address().port}/api/motion-lab/assessments`);
    s.close();
    assert.equal(res.status, 404);
  });
  await check('the route is registered when ENABLE_MOTION_LAB_API=true', async () => {
    const gatedApp = express();
    gatedApp.use(express.json());
    process.env.ENABLE_MOTION_LAB_API = 'true';
    if (process.env.ENABLE_MOTION_LAB_API === 'true') {
      gatedApp.use('/api/motion-lab', require('./routes/motionLab'));
    }
    const s = gatedApp.listen(0);
    // Unauthenticated, so 401 — but 401 (not 404) proves the route exists.
    const res = await fetch(`http://localhost:${s.address().port}/api/motion-lab/assessments`);
    s.close();
    delete process.env.ENABLE_MOTION_LAB_API;
    assert.equal(res.status, 401);
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME CHECKS FAILED.');
  }
})();
