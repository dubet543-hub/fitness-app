// Verification for the Calorie Calculator (Mifflin-St Jeor) formula and its
// routes. Plain node + assert, no test framework — same style and stubbing
// technique as test-motion-lab.js. Run: node test-calorie-calculator.js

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

// ── Pure formula ─────────────────────────────────────────────────────────
console.log('computeCalories (pure formula):');

const { computeCalories } = require('./utils/calorieCalculator');

check('documented test case: Male, 22, 187cm, 88kg, Extremely Active', () => {
  const { bmr, calorieRequirement } = computeCalories({
    age: 22, gender: 'M', heightCm: 187, weightKg: 88, activity: 'Extremely Active',
  });
  assert.equal(bmr, 1943.75);
  assert.equal(calorieRequirement, 3693.125);
});

check('female gender adjustment is -161, not +5', () => {
  const { bmr } = computeCalories({ age: 22, gender: 'F', heightCm: 187, weightKg: 88, activity: 'Sedentary' });
  assert.equal(bmr, (10 * 88) + (6.25 * 187) - (5 * 22) - 161);
});

check('gender match is case-insensitive and trims whitespace (both genders)', () => {
  const m1 = computeCalories({ age: 30, gender: ' m ', heightCm: 170, weightKg: 70, activity: 'Sedentary' });
  const m2 = computeCalories({ age: 30, gender: 'Male', heightCm: 170, weightKg: 70, activity: 'Sedentary' });
  assert.equal(m1.bmr, m2.bmr);
  const f1 = computeCalories({ age: 30, gender: ' f ', heightCm: 170, weightKg: 70, activity: 'Sedentary' });
  const f2 = computeCalories({ age: 30, gender: 'Female', heightCm: 170, weightKg: 70, activity: 'Sedentary' });
  assert.equal(f1.bmr, f2.bmr);
});

check('all 5 activity factors match the sheet', () => {
  const base = { age: 25, gender: 'M', heightCm: 180, weightKg: 75 };
  const bmr = computeCalories({ ...base, activity: 'Sedentary' }).bmr;
  const factors = {
    'Sedentary': 1.2, 'Lightly Active': 1.375, 'Moderately Active': 1.55,
    'Very Active': 1.725, 'Extremely Active': 1.9,
  };
  for (const [activity, factor] of Object.entries(factors)) {
    const { calorieRequirement } = computeCalories({ ...base, activity });
    assert.equal(calorieRequirement, bmr * factor);
  }
});

check('unrecognised / empty activity defaults to the Sedentary factor (1.2)', () => {
  const base = { age: 25, gender: 'M', heightCm: 180, weightKg: 75 };
  const a = computeCalories({ ...base, activity: '' });
  const b = computeCalories({ ...base, activity: 'nonsense' });
  const c = computeCalories({ ...base, activity: 'Sedentary' });
  assert.equal(a.calorieRequirement, c.calorieRequirement);
  assert.equal(b.calorieRequirement, c.calorieRequirement);
});

check('activity match is case-insensitive and trims whitespace', () => {
  const base = { age: 25, gender: 'M', heightCm: 180, weightKg: 75 };
  const a = computeCalories({ ...base, activity: '  extremely active  ' });
  const b = computeCalories({ ...base, activity: 'Extremely Active' });
  assert.equal(a.calorieRequirement, b.calorieRequirement);
});

// ── Routes ───────────────────────────────────────────────────────────────
// In-memory fake model + stubbed auth/gate middleware, mirroring
// test-motion-lab.js's technique exactly — no real MongoDB connection.

class FakeCalorieCalculation {
  constructor(doc) {
    Object.assign(this, doc);
    this._id = doc._id || `fake_${++FakeCalorieCalculation._seq}`;
  }
}
FakeCalorieCalculation._seq = 0;
FakeCalorieCalculation._store = [];

FakeCalorieCalculation.create = async (doc) => {
  const clash = FakeCalorieCalculation._store.find(
    (d) => String(d.athlete) === String(doc.athlete) && d.idempotencyKey === doc.idempotencyKey,
  );
  if (clash) {
    const err = new Error('E11000 duplicate key error');
    err.code = 11000;
    throw err;
  }
  // mongoose's real schema default()s createdAt to "now" at insert time;
  // mirror that here since the route never sets it explicitly.
  const record = new FakeCalorieCalculation({ createdAt: new Date(), ...doc });
  FakeCalorieCalculation._store.push(record);
  return record;
};
// Minimal operator support ($gte/$lt/$lte/$gt on Date-ish fields) so the
// one-save-per-day gate's range query can actually be exercised here.
function matchesQuery(doc, query) {
  return Object.entries(query).every(([k, v]) => {
    if (v && typeof v === 'object' && !(v instanceof Date)) {
      const docVal = doc[k] instanceof Date ? doc[k] : new Date(doc[k]);
      return Object.entries(v).every(([op, val]) => {
        switch (op) {
          case '$gte': return docVal >= val;
          case '$lt': return docVal < val;
          case '$lte': return docVal <= val;
          case '$gt': return docVal > val;
          default: return true;
        }
      });
    }
    return String(doc[k]) === String(v);
  });
}
FakeCalorieCalculation.findOne = async (q) =>
  FakeCalorieCalculation._store.find((d) => matchesQuery(d, q)) || null;
FakeCalorieCalculation.find = (q) => {
  let results = FakeCalorieCalculation._store.filter((d) =>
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

stub('./models/CalorieCalculation', FakeCalorieCalculation);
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
delete require.cache[require.resolve('./routes/calorieCalculator')];

const jwt = require('jsonwebtoken');
process.env.JWT_SECRET = process.env.JWT_SECRET || 'test-secret';
const tokenFor = (userId) => jwt.sign({ id: userId }, process.env.JWT_SECRET);

const express = require('express');
const app = express();
app.use(express.json());
app.use('/api/calorie-calculator', require('./routes/calorieCalculator'));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}/api/calorie-calculator`;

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

const payload = (overrides = {}) => ({
  name: 'Suyog Bhagwat', age: 22, gender: 'M', heightCm: 187, weightKg: 88,
  activity: 'Extremely Active', savedAt: '2026-11-18T12:00:00.000Z',
  idempotencyKey: 'cal-key-1',
  ...overrides,
});

console.log('\nPOST/GET /api/calorie-calculator:');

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

  await check('POST rejects a non-positive age/height/weight', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: payload({ age: 0 }) });
    assert.equal(r.status, 400);
  });

  await check('POST rejects a missing idempotencyKey', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: { ...payload(), idempotencyKey: undefined } });
    assert.equal(r.status, 400);
  });

  await check('POST saves and returns the SERVER-computed bmr/calorieRequirement, ignoring any client-submitted value', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: payload({
      // Deliberately wrong — the route must never trust these.
      bmr: 1, calorieRequirement: 1,
    }) });
    assert.equal(r.status, 201);
    assert.equal(r.body.bmr, 1943.75);
    assert.equal(r.body.calorieRequirement, 3693.125);
  });

  await check('a retried POST with the SAME idempotencyKey returns the existing record (200), not a duplicate', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: payload({ age: 99 }) }); // different body, same key
    assert.equal(r.status, 200);
    assert.equal(r.body.age, 22); // the original save, not the retried body
    const history = await call('GET', '/', { token: tokenFor('u1') });
    assert.equal(history.body.length, 1); // no duplicate created
  });

  await check('a second save the same day is rejected — only one save per calendar day', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: payload({
      age: 23, weightKg: 90, idempotencyKey: 'cal-key-2',
    }) });
    assert.equal(r.status, 409);
    assert.equal(r.body.reasonCode, 'ALREADY_SAVED_TODAY');
    const history = await call('GET', '/', { token: tokenFor('u1') });
    assert.equal(history.body.length, 1); // still just the first save
  });

  await check('once a new day begins, a new save succeeds and adds a SECOND history record — it never overwrites the first', async () => {
    // Simulate "yesterday" having already happened by backdating the existing
    // record's createdAt directly in the store — the only way to move real
    // time in this in-memory harness.
    FakeCalorieCalculation._store[0].createdAt = new Date(Date.now() - 2 * 24 * 60 * 60 * 1000);

    const r = await call('POST', '/', { token: tokenFor('u1'), body: payload({
      age: 23, weightKg: 90, savedAt: '2026-11-19T12:00:00.000Z', idempotencyKey: 'cal-key-2',
    }) });
    assert.equal(r.status, 201);

    const history = await call('GET', '/', { token: tokenFor('u1') });
    assert.equal(history.body.length, 2);
    // newest first (by savedAt)
    assert.equal(history.body[0].idempotencyKey, 'cal-key-2');
    assert.equal(history.body[1].idempotencyKey, 'cal-key-1');
    // the first save's values are still exactly as originally computed —
    // untouched by the second save.
    assert.equal(history.body[1].bmr, 1943.75);
  });

  await check('account isolation: u2 sees no history at all, even though u1 has 2 saved records', async () => {
    const r = await call('GET', '/', { token: tokenFor('u2') });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body, []);
  });

  server.close();
  console.log(`\n${passed} checks passed.`);
})();
