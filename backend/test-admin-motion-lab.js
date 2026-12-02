// Verification for the admin-only, read-only Motion Lab history endpoint
// (routes/adminMotionLab.js). Plain node + assert, same in-memory-stub
// style as test-motion-lab-pilot.js / test-calorie-calculator.js.
// Run: node test-admin-motion-lab.js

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

// ── Fake MotionLabAssessment store ──────────────────────────────────────
class FakeAssessment {
  constructor(doc) { Object.assign(this, doc); }
  toObject() { return { ...this }; }
}
const STORE = [
  // Athlete A — one current (has algorithmVersion), one legacy (doesn't).
  new FakeAssessment({
    _id: 'a1', athlete: 'athleteA', tool: 'posture', assessedAt: new Date('2026-11-01'),
    algorithmVersion: 'posture-v2-2026-11-27', results: { frontal: { results: [], findings: [] } },
  }),
  new FakeAssessment({
    _id: 'a2', athlete: 'athleteA', tool: 'running', assessedAt: new Date('2026-10-01'),
    results: { trunkLean: 1, kneeDrive: 2, hipDrop: 3, armSwing: 4, headPosition: 5, footStrike: 'heel', cadence: 170, overallScore: 80 },
  }),
  new FakeAssessment({
    _id: 'a3', athlete: 'athleteA', tool: 'bowling', assessedAt: new Date('2026-09-01'),
    algorithmVersion: 'bowling-v2-2026-11-27', results: { type: 'fast', trunkLean: 1, armArc: 2, frontKnee: 3, headPosition: 4, bodyTilt: 5 },
  }),
  // Athlete B — must never leak into athlete A's results.
  new FakeAssessment({
    _id: 'b1', athlete: 'athleteB', tool: 'posture', assessedAt: new Date('2026-11-05'),
    algorithmVersion: 'posture-v2-2026-11-27', results: { frontal: { results: [], findings: [] } },
  }),
];

const FakeMotionLabAssessment = {
  find(query) {
    let results = STORE.filter((d) => String(d.athlete) === String(query.athlete) &&
      (query.tool === undefined || d.tool === query.tool));
    const chain = {
      sort(spec) {
        const [[field, dir]] = Object.entries(spec);
        results = [...results].sort((a, b) => dir === -1 ? (b[field] - a[field]) : (a[field] - b[field]));
        return chain;
      },
      skip(n) { results = results.slice(n); return chain; },
      limit(n) { results = results.slice(0, n); return chain; },
      select() { return chain; }, // no-op: fake docs have no __v to strip
      then(resolve, reject) { Promise.resolve(results).then(resolve, reject); },
    };
    return chain;
  },
};
stub('./models/MotionLabAssessment', FakeMotionLabAssessment);
delete require.cache[require.resolve('./routes/adminMotionLab')];
delete require.cache[require.resolve('./middleware/auth')];

const express = require('express');
const { requireAdmin } = require('./middleware/auth');

function appAs(user) {
  const app = express();
  app.use(express.json());
  app.use((req, res, next) => { req.user = user; next(); });
  app.use(requireAdmin);
  app.use('/api/admin', require('./routes/adminMotionLab'));
  return app;
}

async function call(app, path) {
  const server = app.listen(0);
  try {
    const res = await fetch(`http://localhost:${server.address().port}${path}`);
    return { status: res.status, body: await res.json().catch(() => null) };
  } finally {
    server.close();
  }
}

(async () => {
  console.log('GET /api/admin/athletes/:id/motion-lab:');

  await check('non-admin is rejected with 403', async () => {
    const r = await call(appAs({ role: 'athlete' }), '/api/admin/athletes/athleteA/motion-lab');
    assert.equal(r.status, 403);
  });

  const admin = appAs({ role: 'admin' });

  await check('admin can read any athlete\'s assessments, newest first', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/motion-lab');
    assert.equal(r.status, 200);
    assert.equal(r.body.length, 3);
    assert.equal(r.body[0]._id, 'a1'); // Nov 1, newest
    assert.equal(r.body[2]._id, 'a3'); // Sep 1, oldest
  });

  await check('a current record is marked isLegacy: false', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/motion-lab?tool=posture');
    assert.equal(r.body[0].isLegacy, false);
  });

  await check('a record with no algorithmVersion is marked isLegacy: true', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/motion-lab?tool=running');
    assert.equal(r.body[0].isLegacy, true);
  });

  await check('tool filter narrows results to that tool only', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/motion-lab?tool=bowling');
    assert.equal(r.body.length, 1);
    assert.equal(r.body[0].tool, 'bowling');
  });

  await check('an unsupported tool filter is rejected', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/motion-lab?tool=yoga');
    assert.equal(r.status, 400);
  });

  await check('pagination: limit caps results', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/motion-lab?limit=1');
    assert.equal(r.body.length, 1);
  });

  await check('pagination: skip offsets results', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/motion-lab?skip=1&limit=1');
    assert.equal(r.body[0]._id, 'a2');
  });

  await check('account isolation: athlete B\'s record never appears for athlete A', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/motion-lab');
    assert(r.body.every((a) => a._id !== 'b1'));
  });

  await check('athlete B sees only their own record', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteB/motion-lab');
    assert.equal(r.body.length, 1);
    assert.equal(r.body[0]._id, 'b1');
  });

  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
