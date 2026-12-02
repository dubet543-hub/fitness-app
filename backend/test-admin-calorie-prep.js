// Verification for the admin-only, read-only Calorie Calculator +
// Preparation Calendar history endpoints (routes/adminAssessments.js).
// Plain node + assert, same in-memory-stub style as
// test-admin-motion-lab.js / test-calorie-calculator.js.
// Run: node test-admin-calorie-prep.js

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

function fakeFindFactory(store) {
  return (query) => {
    let results = store.filter((d) =>
      String(d.athlete) === String(query.athlete) &&
      (query.format === undefined || d.format === query.format));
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
      select() { return chain; }, // no-op: fake docs have no __v to strip
      then(resolve, reject) { Promise.resolve(results).then(resolve, reject); },
    };
    return chain;
  };
}

// ── Fake CalorieCalculation store ───────────────────────────────────────
const CALORIE_STORE = [
  { _id: 'c1', athlete: 'athleteA', savedAt: new Date('2026-11-20'), bmr: 1943.75, calorieRequirement: 3693.125 },
  { _id: 'c2', athlete: 'athleteA', savedAt: new Date('2026-11-18'), bmr: 1800, calorieRequirement: 2800 },
  { _id: 'c3', athlete: 'athleteB', savedAt: new Date('2026-11-19'), bmr: 1500, calorieRequirement: 2200 }, // must never leak into athlete A
];
stub('./models/CalorieCalculation', { find: fakeFindFactory(CALORIE_STORE) });

// ── Fake PreparationCalendarEntry store ─────────────────────────────────
const PREP_STORE = [
  { _id: 'p1', athlete: 'athleteA', format: 'days', savedAt: new Date('2026-11-10'), week: 3, protocol: 'Standard Periodization (GPP + SPP)' },
  { _id: 'p2', athlete: 'athleteA', format: 't20', savedAt: new Date('2026-11-12'), week: 5, protocol: 'Standard Periodization (GPP + SPP)' },
  { _id: 'p3', athlete: 'athleteA', format: 'days', savedAt: new Date('2026-11-01'), week: 1, protocol: 'Standard Periodization (GPP + SPP)' },
  { _id: 'p4', athlete: 'athleteB', format: 'days', savedAt: new Date('2026-11-11'), week: 2, protocol: 'Standard Periodization (GPP + SPP)' }, // must never leak into athlete A
];
stub('./models/PreparationCalendarEntry', { find: fakeFindFactory(PREP_STORE) });

delete require.cache[require.resolve('./routes/adminAssessments')];
delete require.cache[require.resolve('./middleware/auth')];

const express = require('express');
const { requireAdmin } = require('./middleware/auth');

function appAs(user) {
  const app = express();
  app.use(express.json());
  app.use((req, res, next) => { req.user = user; next(); });
  app.use(requireAdmin);
  app.use('/api/admin', require('./routes/adminAssessments'));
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
  console.log('GET /api/admin/athletes/:id/calorie-calculator:');

  await check('non-admin is rejected with 403', async () => {
    const r = await call(appAs({ role: 'athlete' }), '/api/admin/athletes/athleteA/calorie-calculator');
    assert.equal(r.status, 403);
  });

  const admin = appAs({ role: 'admin' });

  await check('admin can read any athlete\'s history, newest first, stored values verbatim', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/calorie-calculator');
    assert.equal(r.status, 200);
    assert.equal(r.body.length, 2);
    assert.equal(r.body[0]._id, 'c1'); // Nov 20, newest
    assert.equal(r.body[0].bmr, 1943.75);
    assert.equal(r.body[0].calorieRequirement, 3693.125);
  });

  await check('pagination: limit caps results', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/calorie-calculator?limit=1');
    assert.equal(r.body.length, 1);
  });

  await check('pagination: skip offsets results', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/calorie-calculator?skip=1&limit=1');
    assert.equal(r.body[0]._id, 'c2');
  });

  await check('account isolation: athlete B\'s calorie record never appears for athlete A', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/calorie-calculator');
    assert(r.body.every((d) => d._id !== 'c3'));
  });

  console.log('\nGET /api/admin/athletes/:id/preparation-calendar:');

  await check('non-admin is rejected with 403', async () => {
    const r = await call(appAs({ role: 'athlete' }), '/api/admin/athletes/athleteA/preparation-calendar');
    assert.equal(r.status, 403);
  });

  await check('admin can read any athlete\'s history across both formats, newest first', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/preparation-calendar');
    assert.equal(r.status, 200);
    assert.equal(r.body.length, 3);
    assert.equal(r.body[0]._id, 'p2'); // Nov 12, newest
  });

  await check('format=days filter isolates Days entries only — never a T20 row', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/preparation-calendar?format=days');
    assert.equal(r.body.length, 2);
    assert(r.body.every((d) => d.format === 'days'));
  });

  await check('format=t20 filter isolates T20 entries only — never a Days row', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/preparation-calendar?format=t20');
    assert.equal(r.body.length, 1);
    assert.equal(r.body[0]._id, 'p2');
    assert.equal(r.body[0].format, 't20');
  });

  await check('an unsupported format filter is rejected', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/preparation-calendar?format=odi');
    assert.equal(r.status, 400);
  });

  await check('account isolation: athlete B\'s prep-calendar record never appears for athlete A', async () => {
    const r = await call(admin, '/api/admin/athletes/athleteA/preparation-calendar');
    assert(r.body.every((d) => d._id !== 'p4'));
  });

  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
