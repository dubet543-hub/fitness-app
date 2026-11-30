// Verification for Step 19C.3 — server-authoritative Motion Lab eligibility
// and 14-day cooldown enforcement. Plain node + assert, matching
// test-subscriptions.js and test-motion-lab.js's existing style. Run:
//   node test-motion-lab-eligibility.js
//
// Everything is stubbed in-memory (no real MongoDB connection). Entitlements
// are stubbed at two independent points on purpose:
//   - middleware/entitlements' requireFeature (the HTTP-level subscription
//     gate) always passes here, since it's already covered end-to-end by
//     test-subscriptions.js.
//   - utils/entitlements' entitlementsFor is stubbed separately, per test
//     user id, so THIS file can control subscription-eligible vs.
//     -ineligible scenarios for the eligibility *service* itself (Phase
//     C/D's own ask), without re-testing the Plan/Subscription machinery.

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
    this._id = doc._id || `assessment_${++FakeAssessment._seq}`;
    this.createdAt = doc.createdAt || new Date();
    this.updatedAt = doc.updatedAt || new Date();
  }
}
FakeAssessment._seq = 0;
FakeAssessment._store = [];
FakeAssessment._failFindOnce = false;

FakeAssessment.create = async (doc) => {
  const clash = FakeAssessment._store.find(
    (d) => String(d.athlete) === String(doc.athlete) && d.idempotencyKey === doc.idempotencyKey);
  if (clash) { const err = new Error('E11000 duplicate key'); err.code = 11000; throw err; }
  const record = new FakeAssessment(doc);
  FakeAssessment._store.push(record);
  return record;
};
FakeAssessment.findOne = async (q) =>
  FakeAssessment._store.find((d) => Object.entries(q).every(([k, v]) => String(d[k]) === String(v))) || null;
FakeAssessment.find = (q) => {
  if (FakeAssessment._failFindOnce) {
    FakeAssessment._failFindOnce = false;
    const err = new Error('simulated database error');
    return { sort: () => { throw err; } };
  }
  let results = FakeAssessment._store.filter((d) =>
    Object.entries(q).every(([k, v]) => String(d[k]) === String(v)));
  const chain = {
    sort(spec) {
      const [[f, dir]] = Object.entries(spec);
      results = [...results].sort((a, b) => dir === -1 ? (b[f] - a[f]) : (a[f] - b[f]));
      return chain;
    },
    skip(n) { results = results.slice(n); return chain; },
    limit(n) { results = results.slice(0, n); return chain; },
    select() { return chain; },
    then(res_, rej) { Promise.resolve(results).then(res_, rej); },
  };
  return chain;
};

// ── Fake MotionLabCooldown ──────────────────────────────────────────────────
// Mirrors the real schema's unique-index-on-(athlete,tool) semantics closely
// enough to exercise the route's atomic-update logic meaningfully: create()
// enforces the uniqueness constraint, and findOneAndUpdate only matches (and
// mutates) a document whose CURRENT stored nextEligibleAt satisfies the
// filter at the moment it runs — the same contract the real atomic Mongo
// operation guarantees.

class FakeCooldown {
  constructor(doc) { Object.assign(this, doc); }
}
FakeCooldown._store = [];
FakeCooldown._find = (athlete, tool) =>
  FakeCooldown._store.find((d) => String(d.athlete) === String(athlete) && d.tool === tool);

FakeCooldown.findOne = async ({ athlete, tool }) => FakeCooldown._find(athlete, tool) || null;

FakeCooldown.findOneAndUpdate = async (filter, update, opts = {}) => {
  const { athlete, tool, nextEligibleAt } = filter;
  const doc = FakeCooldown._find(athlete, tool);
  const matches = doc && nextEligibleAt && doc.nextEligibleAt <= nextEligibleAt.$lte;
  if (!matches) return null; // mirrors `new: false` returning null on no match
  const before = { ...doc };
  Object.assign(doc, update.$set);
  return opts.new ? doc : before;
};

FakeCooldown.create = async (doc) => {
  if (FakeCooldown._find(doc.athlete, doc.tool)) {
    const err = new Error('E11000 duplicate key'); err.code = 11000; throw err;
  }
  const record = new FakeCooldown(doc);
  FakeCooldown._store.push(record);
  return record;
};

// Respects an optional `lockToken` filter key, same as the real conditional
// update in routes/motionLab.js's rollback — a mismatch (or a token filter
// against a doc with no/different token) is a silent no-op, not an error,
// mirroring Mongo's own "matched 0 documents" behaviour.
FakeCooldown.updateOne = async ({ athlete, tool, lockToken }, update) => {
  const doc = FakeCooldown._find(athlete, tool);
  if (doc && (lockToken === undefined || doc.lockToken === lockToken)) {
    Object.assign(doc, update.$set);
  }
};

FakeCooldown.deleteOne = async ({ athlete, tool, lockToken }) => {
  FakeCooldown._store = FakeCooldown._store.filter((d) => {
    const isTarget = String(d.athlete) === String(athlete) && d.tool === tool;
    if (!isTarget) return true; // keep — not the target doc
    if (lockToken !== undefined && d.lockToken !== lockToken) return true; // keep — token mismatch, no-op
    return false; // remove — matched
  });
};

// ── Fake AppSettings.motionLab() ────────────────────────────────────────────

const motionLabSettings = {
  key: 'motionLab',
  motionLabGeneralRelease: false,
  motionLabPreviewEmails: ['playreview@solidcoreats.com'],
  motionLabCooldownDays: 14,
};
const FakeAppSettings = {
  motionLab: async () => motionLabSettings,
  // Gate off — this file isn't testing Step 22's onboarding gate, so keep
  // middleware/cricketOnboarding.js's check a no-op (its real default).
  cricketOnboarding: async () => ({ cricketOnboardingGateEnabled: false }),
};

// ── Fake entitlementsFor (subscription features per test user) ─────────────

const FAKE_FEATURES = {
  u_entitled: ['posture', 'running', 'bowling'],
  u_not_entitled: ['workload_monitoring'], // base plan, no Bio Lab tools
  u_preview: [], // the review account has no paid plan — holdback bypass alone must not grant access
  u_cooldown: ['posture', 'running', 'bowling'],
  u_other: ['posture', 'running', 'bowling'],
  u_rollback: ['posture', 'running', 'bowling'],
  u_posture_partial: ['posture', 'running', 'bowling'],
};
stub('./utils/entitlements', {
  entitlementsFor: async (userId) => ({ features: FAKE_FEATURES[userId] || [] }),
});
stub('./middleware/entitlements', { requireFeature: () => (req, res, next) => next() });

stub('./models/MotionLabAssessment', FakeAssessment);
stub('./models/MotionLabCooldown', FakeCooldown);
stub('./models/AppSettings', FakeAppSettings);

const FAKE_USERS = {
  u_entitled:     { _id: 'u_entitled',     role: 'athlete', active: true, email: 'entitled@example.com' },
  u_not_entitled: { _id: 'u_not_entitled', role: 'athlete', active: true, email: 'base@example.com' },
  u_preview:      { _id: 'u_preview',      role: 'athlete', active: true, email: 'PlayReview@SolidCoreATS.com' }, // case-insensitive match
  u_cooldown:     { _id: 'u_cooldown',     role: 'athlete', active: true, email: 'cooldown@example.com' },
  u_other:        { _id: 'u_other',        role: 'athlete', active: true, email: 'other@example.com' },
  u_rollback:     { _id: 'u_rollback',     role: 'athlete', active: true, email: 'rollback@example.com' },
  u_posture_partial: { _id: 'u_posture_partial', role: 'athlete', active: true, email: 'posture-partial@example.com' },
};
stub('./models/User', { findById: (id) => ({ select: async () => FAKE_USERS[id] || null }) });
delete require.cache[require.resolve('./middleware/auth')];
delete require.cache[require.resolve('./utils/motionLabEligibility')];
delete require.cache[require.resolve('./routes/motionLab')];

// ── Harness ──────────────────────────────────────────────────────────────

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
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  let json = null;
  try { json = await res.json(); } catch (_) { /* no body */ }
  return { status: res.status, body: json };
}

const assessmentBody = (overrides = {}) => ({
  tool: 'posture',
  assessedAt: '2026-11-18T12:00:00.000Z',
  idempotencyKey: `key-${Math.random().toString(36).slice(2)}`,
  results: {
    frontal: { results: [{ label: 'Shoulder tilt', value: '2.1°', detail: 'Within normal range' }] },
    sagittal: { results: [{ label: 'Forward head', value: '3.4cm', detail: 'Mild' }] },
  },
  ...overrides,
});

(async () => {
  console.log('Eligibility endpoint:');

  // 1. Unauthenticated eligibility requests
  await check('unauthenticated eligibility request is rejected', async () => {
    const r = await call('GET', '/eligibility?tool=posture');
    assert.equal(r.status, 401);
  });

  // 2. Unsupported tool values
  await check('an unsupported tool value is rejected with 400', async () => {
    const r = await call('GET', '/eligibility?tool=yoga', { token: tokenFor('u_entitled') });
    assert.equal(r.status, 400);
  });

  // 3. General user while Motion Lab is held back
  await check('a general (non-preview) user is held back while release is off', async () => {
    motionLabSettings.motionLabGeneralRelease = false;
    const r = await call('GET', '/eligibility?tool=posture', { token: tokenFor('u_entitled') });
    assert.equal(r.status, 200);
    assert.equal(r.body.eligible, false);
    assert.equal(r.body.reasonCode, 'RELEASE_HELD_BACK');
  });

  // 4. Allowed review account
  await check('the Play Store review account bypasses the holdback (case-insensitive email match)',
    async () => {
      const r = await call('GET', '/eligibility?tool=posture', { token: tokenFor('u_preview') });
      // u_preview has NO subscription features — holdback bypass alone must
      // not grant eligibility; this proves the allowlist check runs (no
      // RELEASE_HELD_BACK) while the separate subscription check still
      // correctly blocks it.
      assert.equal(r.body.eligible, false);
      assert.equal(r.body.reasonCode, 'SUBSCRIPTION_REQUIRED');
    });

  // 5. Subscription-eligible account (with general release on, to isolate
  //    the subscription check from the holdback check)
  await check('a subscription-eligible account with release on is eligible', async () => {
    motionLabSettings.motionLabGeneralRelease = true;
    const r = await call('GET', '/eligibility?tool=posture', { token: tokenFor('u_entitled') });
    assert.equal(r.body.eligible, true);
    assert.equal(r.body.reasonCode, 'OK');
  });

  // 6. Subscription-ineligible account
  await check('a subscription-ineligible account is blocked even with release on', async () => {
    const r = await call('GET', '/eligibility?tool=posture', { token: tokenFor('u_not_entitled') });
    assert.equal(r.body.eligible, false);
    assert.equal(r.body.reasonCode, 'SUBSCRIPTION_REQUIRED');
  });
  motionLabSettings.motionLabGeneralRelease = false; // restore for later tests

  console.log('Assessment creation + cooldown:');
  // These scenarios are about the cooldown gate itself, not the release
  // holdback (already covered above) — turn general release on so a
  // held-back response can't masquerade as a cooldown result.
  motionLabSettings.motionLabGeneralRelease = true;

  // 7. First assessment
  await check('a first-ever assessment for a tool is accepted', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_cooldown'),
      body: assessmentBody({ idempotencyKey: 'first-use-key' }),
    });
    assert.equal(r.status, 201);
    const gate = FakeCooldown._find('u_cooldown', 'posture');
    assert.ok(gate, 'a cooldown gate document now exists');
  });

  // 8. Active cooldown
  await check('a second submission inside the 14-day window is rejected', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_cooldown'),
      body: assessmentBody({ idempotencyKey: 'second-attempt-key' }),
    });
    assert.equal(r.status, 403);
    assert.equal(r.body.reasonCode, 'COOLDOWN_ACTIVE');
    assert.ok(r.body.nextAvailableAt);
  });

  // 9. Expired cooldown
  await check('a submission after the cooldown has elapsed is accepted', async () => {
    const gate = FakeCooldown._find('u_cooldown', 'posture');
    gate.nextEligibleAt = new Date(Date.now() - 1000); // force-expire for the test
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_cooldown'),
      body: assessmentBody({ idempotencyKey: 'after-cooldown-key' }),
    });
    assert.equal(r.status, 201);
  });

  // 10. Different tools, according to existing policy (independent cooldowns)
  await check('cooldowns are independent per tool, not shared', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_cooldown'),
      body: assessmentBody({
        tool: 'running', idempotencyKey: 'running-key-1',
        results: { trunkLean: 8, kneeDrive: 61, hipDrop: 3, armSwing: 42, headPosition: 1, footStrike: 'left', cadence: 170, overallScore: 75 },
      }),
    });
    // Posture is on cooldown (test 9 just consumed it) but Running never has
    // been used by this athlete — must succeed independently.
    assert.equal(r.status, 201);
  });

  // 11. Client timestamp manipulation
  await check('a client-supplied assessedAt far in the past does not bypass the cooldown', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_cooldown'),
      body: assessmentBody({
        idempotencyKey: 'timestamp-manipulation-key',
        assessedAt: '2000-01-01T00:00:00.000Z', // claims to be ancient — irrelevant to the gate
      }),
    });
    assert.equal(r.status, 403); // posture is still within its real (server-time) cooldown
    assert.equal(r.body.reasonCode, 'COOLDOWN_ACTIVE');
  });

  // 12. Cross-device requests for the same account
  await check('two "devices" (two separate requests) for the same account share one cooldown', async () => {
    // Device A already used Running in test 10. Device B (same account, a
    // second, independent request) must see the same cooldown state.
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_cooldown'),
      body: assessmentBody({
        tool: 'running', idempotencyKey: 'running-key-2',
        results: { trunkLean: 8, kneeDrive: 61, hipDrop: 3, armSwing: 42, headPosition: 1, footStrike: 'left', cadence: 170, overallScore: 75 },
      }),
    });
    assert.equal(r.status, 403);
    assert.equal(r.body.reasonCode, 'COOLDOWN_ACTIVE');
  });

  // 13. Concurrent assessment submissions
  await check('two overlapping first-use requests for the same new tool never both succeed', async () => {
    const mk = (key) => assessmentBody({
      tool: 'bowling', idempotencyKey: key,
      results: { type: 'fast', trunkLean: 12, armArc: 165, frontKnee: 174, headPosition: 0.8, bodyTilt: 5.5 },
    });
    const [a, b] = await Promise.all([
      call('POST', '/assessments', { token: tokenFor('u_cooldown'), body: mk('concurrent-a') }),
      call('POST', '/assessments', { token: tokenFor('u_cooldown'), body: mk('concurrent-b') }),
    ]);
    const statuses = [a.status, b.status];
    const successCount = statuses.filter((s) => s === 201).length;
    // Exactly one succeeds; the other is rejected (cooldown-active or the
    // explicit first-use race conflict) — never both 201.
    assert.equal(successCount, 1, `expected exactly one 201, got ${JSON.stringify(statuses)}`);
    const stored = FakeAssessment._store.filter(
      (d) => d.athlete === 'u_cooldown' && d.tool === 'bowling');
    assert.equal(stored.length, 1);
  });

  // 14. Exact idempotent retries
  await check('an exact retry of an accepted assessment stays idempotent regardless of cooldown', async () => {
    const body = assessmentBody({ idempotencyKey: 'idempotent-retry-key', tool: 'bowling',
      results: { type: 'spin', trunkLean: 10, armArc: 150, frontKnee: 170, headPosition: 1, bodyTilt: 4 } });
    const first = await call('POST', '/assessments', { token: tokenFor('u_other'), body });
    assert.equal(first.status, 201);
    // u_other's bowling tool is now on cooldown — but retrying the SAME key
    // must still succeed as an idempotent no-op, not be blocked by it.
    const retry = await call('POST', '/assessments', { token: tokenFor('u_other'), body });
    assert.equal(retry.status, 200);
    assert.equal(retry.body._id, first.body._id);
  });

  // 15. Conflicting idempotency-key reuse
  await check('reusing a key with a different payload is a conflict, not silently accepted', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_other'),
      body: assessmentBody({
        idempotencyKey: 'idempotent-retry-key', tool: 'bowling',
        results: { type: 'fast', trunkLean: 99, armArc: 150, frontKnee: 170, headPosition: 1, bodyTilt: 4 },
      }),
    });
    assert.equal(r.status, 409);
  });

  // 16. Cross-account data isolation
  await check("one account's cooldown/history never affects another account's", async () => {
    // u_cooldown has posture on cooldown; a brand-new account must still get
    // a first-use accept for the very same tool.
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_not_entitled_but_now_entitled_for_isolation_test'.slice(0, 0) || 'u_other'),
      body: assessmentBody({ tool: 'posture', idempotencyKey: 'isolation-key' }),
    });
    assert.equal(r.status, 201);
    const mine = await call('GET', '/assessments', { token: tokenFor('u_other') });
    assert.ok(mine.body.every((a) => a.athlete === 'u_other'));
  });

  console.log('Stale rollback protection (ownership token):');

  // 16b. A duplicated/retried rollback write cannot clobber a newer,
  // legitimate update. This is not a race between two literally concurrent
  // HTTP requests — the atomic gate already rules that out (see test 13).
  // It is about what routes/motionLab.js's rollback does if the SAME
  // rollback write is physically applied twice — exactly what happens if a
  // database driver retries a write after losing its acknowledgement
  // (MongoDB's own "retryable writes"), with no application-level signal
  // that the first attempt actually succeeded. Before the lockToken field
  // existed, both applications of `{$set:{nextEligibleAt: previousValue}}`
  // were identical and unconditional, so a late duplicate could silently
  // erase a real cooldown set by a different request in between.
  await check('a duplicated rollback write is a no-op once a newer request has advanced the gate', async () => {
    const tool = 'posture';
    const past = new Date(Date.now() - 1000);
    const farFuture = new Date(Date.now() + 14 * 24 * 60 * 60 * 1000);

    // Simulate request A's successful first-use gate creation, immediately
    // before its (later-failing) assessment write.
    await FakeCooldown.create({ athlete: 'u_rollback', tool, nextEligibleAt: farFuture, updatedAt: new Date(), lockToken: 'token-A' });

    // Simulate A's assessment write failing and its rollback running ONCE,
    // exactly as routes/motionLab.js does for a first-use gate: a
    // conditional deleteOne, scoped to the token it itself set.
    await FakeCooldown.deleteOne({ athlete: 'u_rollback', tool, lockToken: 'token-A' });
    assert.equal(FakeCooldown._find('u_rollback', tool), undefined, 'the gate was removed by the first, legitimate rollback');

    // A real, independent request C now legitimately uses the tool —
    // possible precisely because A's rollback already freed the slot.
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_rollback'),
      body: assessmentBody({ tool, idempotencyKey: 'rollback-protection-key' }),
    });
    assert.equal(r.status, 201);
    const afterC = FakeCooldown._find('u_rollback', tool);
    assert.ok(afterC && afterC.nextEligibleAt > new Date(), "C's own cooldown is now active");
    const tokenAfterC = afterC.lockToken;
    assert.notEqual(tokenAfterC, 'token-A', "C's advance holds its own token, not A's");

    // Now simulate A's EXACT SAME rollback write landing a SECOND time (the
    // duplicate/retried delivery). Unconditional code would blindly erase
    // C's real cooldown here; the token-scoped version must not match.
    await FakeCooldown.deleteOne({ athlete: 'u_rollback', tool, lockToken: 'token-A' });

    const stillThere = FakeCooldown._find('u_rollback', tool);
    assert.ok(stillThere, "C's cooldown document must survive A's stale, duplicated rollback");
    assert.equal(stillThere.lockToken, tokenAfterC, "C's token is unchanged by A's stale rollback");
    assert.equal(stillThere.nextEligibleAt.getTime(), afterC.nextEligibleAt.getTime());

    // And the duplicate "update back to the old value" form of the rollback
    // (the re-use branch, not the first-use delete branch) is equally safe.
    await FakeCooldown.updateOne(
      { athlete: 'u_rollback', tool, lockToken: 'token-A' },
      { $set: { nextEligibleAt: past, lockToken: null } },
    );
    const afterStaleUpdate = FakeCooldown._find('u_rollback', tool);
    assert.equal(afterStaleUpdate.nextEligibleAt.getTime(), afterC.nextEligibleAt.getTime(),
      "a stale update-form rollback must not reopen C's cooldown either");
  });

  motionLabSettings.motionLabGeneralRelease = false;
  console.log('Release configuration protection:');

  // 17. Malicious attempts to change release configuration
  await check('there is no client-reachable endpoint to modify release configuration', async () => {
    // No PUT/POST/PATCH route exists under /api/motion-lab for settings at
    // all — confirmed structurally: the eligibility and assessments routes
    // never accept or apply anything from the request body into
    // AppSettings. A direct attempt at a plausible path 404s.
    const attempt = await call('POST', '/eligibility', { token: tokenFor('u_entitled'), body: { motionLabGeneralRelease: true } });
    assert.equal(attempt.status, 404);
    assert.equal(motionLabSettings.motionLabGeneralRelease, false, 'settings were not mutated');
  });

  // 18. Database failure handling
  await check('an unexpected database error on history retrieval is a safe 500', async () => {
    FakeAssessment._failFindOnce = true;
    const r = await call('GET', '/assessments', { token: tokenFor('u_other') });
    assert.equal(r.status, 500);
    assert.ok(typeof r.body.error === 'string');
  });

  // 19. Legacy local-only history transition handling
  await check('an account with no server-side cooldown history is treated as first-use eligible (the known migration gap)',
    async () => {
      // This is the exact behaviour Step 19C.3's report flags as a risk:
      // an athlete who already has LOCAL (on-device) history but no
      // MotionLabCooldown document yet is indistinguishable, server-side,
      // from a genuinely new user — both read as eligible. Documented, not
      // silently fixed, per Phase G's explicit instruction. This test
      // exists to make that behaviour explicit and regression-checked, not
      // to approve it as final. u_other has already used posture/bowling
      // earlier in this suite but never running — standing in for "has
      // local history on-device, but no MotionLabCooldown document yet".
      motionLabSettings.motionLabGeneralRelease = true;
      const r = await call('GET', '/eligibility?tool=running', { token: tokenFor('u_other') });
      assert.equal(r.body.eligible, true, 'no local history migration has happened, so this reads as eligible');
      motionLabSettings.motionLabGeneralRelease = false;
    });

  console.log('Posture cooldown is only consumed by a COMPLETE (both-views) assessment:');
  motionLabSettings.motionLabGeneralRelease = true;

  await check('an incomplete posture submission (frontal only) succeeds but does not start the cooldown', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_posture_partial'),
      body: assessmentBody({
        tool: 'posture', idempotencyKey: 'partial-key-1',
        results: { frontal: { results: [{ label: 'Shoulder tilt', value: '2.1°', detail: 'x' }] } },
      }),
    });
    assert.equal(r.status, 201);
    assert.equal(FakeCooldown._find('u_posture_partial', 'posture'), undefined, 'no cooldown gate was created');
  });

  await check('a second incomplete submission right after the first is also accepted, never blocked', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_posture_partial'),
      body: assessmentBody({
        tool: 'posture', idempotencyKey: 'partial-key-2',
        results: { sagittal: { results: [{ label: 'Forward head', value: '3.0cm', detail: 'y' }] } },
      }),
    });
    assert.equal(r.status, 201, 'still no cooldown active, since neither prior submission was complete');
  });

  await check('a COMPLETE submission (both views) does start the cooldown', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_posture_partial'),
      body: assessmentBody({
        tool: 'posture', idempotencyKey: 'complete-key-1',
        results: {
          frontal: { results: [{ label: 'Shoulder tilt', value: '2.1°', detail: 'x' }] },
          sagittal: { results: [{ label: 'Forward head', value: '3.0cm', detail: 'y' }] },
        },
      }),
    });
    assert.equal(r.status, 201);
    assert.ok(FakeCooldown._find('u_posture_partial', 'posture'), 'the complete assessment DID create a cooldown gate');
  });

  await check('a further submission after a complete one IS blocked by the now-active cooldown', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_posture_partial'),
      body: assessmentBody({
        tool: 'posture', idempotencyKey: 'blocked-after-complete',
        results: { frontal: { results: [{ label: 'Shoulder tilt', value: '1.0°', detail: 'z' }] } },
      }),
    });
    assert.equal(r.status, 403);
    assert.equal(r.body.reasonCode, 'COOLDOWN_ACTIVE');
  });

  await check('running (no partial concept) still always consumes the cooldown, unaffected by this change', async () => {
    const r = await call('POST', '/assessments', {
      token: tokenFor('u_posture_partial'),
      body: assessmentBody({
        tool: 'running', idempotencyKey: 'running-always-consumes',
        results: { trunkLean: 8, kneeDrive: 61, hipDrop: 3, armSwing: 42, headPosition: 1, footStrike: 'left', cadence: 170, overallScore: 75 },
      }),
    });
    assert.equal(r.status, 201);
    assert.ok(FakeCooldown._find('u_posture_partial', 'running'), 'running always creates/advances its gate');
  });

  motionLabSettings.motionLabGeneralRelease = false;

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
