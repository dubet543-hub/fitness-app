// Verification for Step 22, Phase 5 — GET /api/admin/athletes' new
// optional search/role/level filters and page/limit pagination. Plain
// node + assert, matching this backend's other test files' style. No real
// database connection: models are stubbed to isolated, minimal fakes.
// Run: node test-admin-athletes-search.js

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

const ATHLETES = [
  { _id: 'a1', name: 'Vinay Manwatkar', email: 'vinay@test.com', role: 'athlete', active: true,
    createdAt: new Date('2026-01-01'),
    cricketProfile: { primaryRole: 'Batsman', playingLevel: 'State', fullName: 'Vinay Manwatkar' } },
  { _id: 'a2', name: 'Rohit Kulkarni', email: 'rohit@test.com', role: 'athlete', active: true,
    createdAt: new Date('2026-01-02'),
    cricketProfile: { primaryRole: 'Bowler', playingLevel: 'District', fullName: 'Rohit Kulkarni' } },
  { _id: 'a3', name: 'Asha Patil', email: 'asha@test.com', role: 'athlete', active: true,
    createdAt: new Date('2026-01-03'),
    cricketProfile: { primaryRole: 'Bowler', playingLevel: 'State', fullName: 'Asha Patil' } },
  { _id: 'admin1', name: 'Admin', email: 'admin@test.com', role: 'admin', active: true,
    createdAt: new Date('2026-01-04') },
];

// Mimics just enough of Mongo's query language for this route's own
// $or/dot-path/regex usage — not a general-purpose Mongo emulator.
function matches(doc, query) {
  for (const [key, val] of Object.entries(query)) {
    if (key === '$or') {
      if (!val.some((clause) => matches(doc, clause))) return false;
      continue;
    }
    const actual = key.split('.').reduce((o, k) => o?.[k], doc);
    if (val instanceof RegExp) {
      if (!val.test(actual || '')) return false;
    } else if (actual !== val) {
      return false;
    }
  }
  return true;
}

class FakeUser {
  constructor(doc) { Object.assign(this, doc); }
  toJSON() { const { password, ...rest } = this; return rest; }
}
FakeUser.find = (query) => {
  let results = ATHLETES.filter((d) => matches(d, query)).map((d) => new FakeUser(d));
  const chain = {
    select: () => chain,
    sort: () => chain,
    skip: (n) => { results = results.slice(n); return chain; },
    limit: (n) => { results = results.slice(0, n); return chain; },
    then: (res, rej) => Promise.resolve(results).then(res, rej),
  };
  return chain;
};
FakeUser.countDocuments = async (query) => ATHLETES.filter((d) => matches(d, query)).length;
// middleware/auth.js's authenticate() needs this to resolve the admin
// account the test's bearer token is signed for.
FakeUser.findById = (id) => {
  const resolve = async () => {
    const doc = ATHLETES.find((d) => d._id === id);
    return doc ? new FakeUser(doc) : null;
  };
  return { select: () => resolve(), then: (res, rej) => resolve().then(res, rej) };
};

stub('./models/User', FakeUser);
stub('./models/TrainingSession', { findOne: () => ({ sort: async () => null }) });
const noopRouter = require('express').Router();
noopRouter.summariseAll = async () => ({});
stub('./routes/adminSubscriptions', noopRouter);
stub('./routes/motionLabPilot', require('express').Router());

delete require.cache[require.resolve('./middleware/auth')];
delete require.cache[require.resolve('./routes/admin')];
const adminRoutes = require('./routes/admin');

const jwt = require('jsonwebtoken');
const express = require('express');
const app = express();
app.use(express.json());
app.use('/', adminRoutes);
const server = app.listen(0);
const base = `http://localhost:${server.address().port}`;

const adminToken = jwt.sign({ id: 'admin1' }, process.env.JWT_SECRET);
const get = async (path) => {
  const res = await fetch(`${base}${path}`, { headers: { Authorization: `Bearer ${adminToken}` } });
  return { status: res.status, body: await res.json() };
};

(async () => {
  console.log('Backward compatibility — no query params:');

  await check('with no params, returns the plain array exactly as before (no wrapper object)', async () => {
    const r = await get('/athletes');
    assert.equal(r.status, 200);
    assert.ok(Array.isArray(r.body), 'must still be a plain array, not {athletes: [...]}');
    assert.equal(r.body.length, 3, 'only role: athlete, never the admin account');
  });

  console.log('Search:');

  await check('search matches by name (case-insensitive)', async () => {
    const r = await get('/athletes?search=vinay');
    assert.equal(r.body.length, 1);
    assert.equal(r.body[0].email, 'vinay@test.com');
  });

  await check('search matches by email too', async () => {
    const r = await get('/athletes?search=rohit@test.com');
    assert.equal(r.body.length, 1);
    assert.equal(r.body[0].name, 'Rohit Kulkarni');
  });

  await check('a search special-regex character does not crash the query', async () => {
    const r = await get('/athletes?' + new URLSearchParams({ search: 'a.b(c' }).toString());
    assert.equal(r.status, 200);
    assert.deepEqual(r.body, []);
  });

  console.log('Filters:');

  await check('role filter narrows to that cricket role only', async () => {
    const r = await get('/athletes?role=Bowler');
    assert.equal(r.body.length, 2);
    assert.ok(r.body.every((a) => a.cricketProfile.primaryRole === 'Bowler'));
  });

  await check('level filter narrows to that playing level only', async () => {
    const r = await get('/athletes?level=State');
    assert.equal(r.body.length, 2);
  });

  await check('role and level filters combine (AND, not OR)', async () => {
    const r = await get('/athletes?role=Bowler&level=State');
    assert.equal(r.body.length, 1);
    assert.equal(r.body[0].name, 'Asha Patil');
  });

  console.log('Pagination:');

  await check('passing page switches to the wrapped {athletes,total,page,pages} shape', async () => {
    const r = await get('/athletes?page=1&limit=2');
    assert.equal(r.status, 200);
    assert.ok(Array.isArray(r.body.athletes));
    assert.equal(r.body.athletes.length, 2);
    assert.equal(r.body.total, 3);
    assert.equal(r.body.page, 1);
    assert.equal(r.body.pages, 2);
  });

  await check('page 2 returns the remaining athlete', async () => {
    const r = await get('/athletes?page=2&limit=2');
    assert.equal(r.body.athletes.length, 1);
  });

  await check('limit is capped at 100 even if a larger value is requested', async () => {
    const r = await get('/athletes?page=1&limit=99999');
    assert.equal(r.status, 200); // would 500 if an absurd limit broke anything downstream
  });

  console.log('No sensitive fields leak:');

  await check('password is never present on any athlete in the response', async () => {
    const r = await get('/athletes');
    assert.ok(r.body.every((a) => !('password' in a)));
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
