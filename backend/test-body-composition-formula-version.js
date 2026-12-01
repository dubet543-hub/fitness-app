// Verification for the Body Composition formulaVersion field (Historical
// Calculation Consistency fix). Plain node + assert, same in-memory-stub
// style as test-calorie-calculator.js / test-motion-lab-pilot.js.
// Run: node test-body-composition-formula-version.js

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

class FakeBodyComposition {
  constructor(doc) {
    Object.assign(this, doc);
    this._id = doc._id || `fake_${++FakeBodyComposition._seq}`;
  }
}
FakeBodyComposition._seq = 0;
FakeBodyComposition._store = [];

FakeBodyComposition.create = async (doc) => {
  const record = new FakeBodyComposition({ createdAt: new Date(), ...doc });
  FakeBodyComposition._store.push(record);
  return record;
};
// Mirrors the real route's POST: upsert on (athlete, date).
FakeBodyComposition.findOneAndUpdate = async (filter, update, opts) => {
  let record = FakeBodyComposition._store.find(
    (d) => String(d.athlete) === String(filter.athlete) &&
      new Date(d.date).getTime() === new Date(filter.date).getTime(),
  );
  if (!record) {
    if (!opts?.upsert) return null;
    record = new FakeBodyComposition({ createdAt: new Date() });
    FakeBodyComposition._store.push(record);
  }
  Object.assign(record, update.$set);
  return record;
};
FakeBodyComposition.find = (q) => {
  let results = FakeBodyComposition._store.filter((d) => String(d.athlete) === String(q.athlete));
  const chain = {
    sort(spec) {
      const [[field, dir]] = Object.entries(spec);
      results = [...results].sort((a, b) => dir === -1
        ? (new Date(b[field]) - new Date(a[field]))
        : (new Date(a[field]) - new Date(b[field])));
      return chain;
    },
    limit(n) { results = results.slice(0, n); return chain; },
    then(resolve, reject) { Promise.resolve(results).then(resolve, reject); },
  };
  return chain;
};

stub('./models/BodyComposition', FakeBodyComposition);
stub('./models/AppSettings', {
  cricketOnboarding: async () => ({ cricketOnboardingGateEnabled: false }),
});
stub('./utils/entitlements', {
  entitlementsFor: async () => ({ status: 'active', features: ['body_composition'] }),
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
delete require.cache[require.resolve('./middleware/entitlements')];
delete require.cache[require.resolve('./routes/bodyComposition')];

const jwt = require('jsonwebtoken');
process.env.JWT_SECRET = process.env.JWT_SECRET || 'test-secret';
const tokenFor = (userId) => jwt.sign({ id: userId }, process.env.JWT_SECRET);

const express = require('express');
const app = express();
app.use(express.json());
app.use('/api/body-composition', require('./routes/bodyComposition'));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}/api/body-composition`;

async function call(method, path, { token, body } = {}) {
  const res = await fetch(`${base}${path}`, {
    method,
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  return { status: res.status, body: await res.json().catch(() => null) };
}

const snapshotPayload = (overrides = {}) => ({
  date: '2026-01-01T00:00:00.000Z',
  isMale: true,
  weightKg: 80, heightCm: 180, neckCm: 38, abdomenCm: 90,
  bfPercent: 12.3, bfKg: 9.84, lbm: 70.16,
  smmPercent: 40.1, smi: 9.5, ffmi: 21.2,
  formulaVersion: 'navy-2026-09',
  ...overrides,
});

(async () => {
  console.log('POST /api/body-composition — formulaVersion:');

  await check('unauthenticated request is rejected', async () => {
    const r = await call('GET', '/');
    assert.equal(r.status, 401);
  });

  await check('POST accepts and stores formulaVersion alongside the computed snapshot', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: snapshotPayload() });
    assert.equal(r.status, 201);
    assert.equal(r.body.formulaVersion, 'navy-2026-09');
    assert.equal(r.body.bfPercent, 12.3);
  });

  await check('GET returns the stored formulaVersion unchanged', async () => {
    const r = await call('GET', '/', { token: tokenFor('u1') });
    assert.equal(r.status, 200);
    assert.equal(r.body.length, 1);
    assert.equal(r.body[0].formulaVersion, 'navy-2026-09');
  });

  await check('formulaVersion is optional — a legacy-style payload (no formulaVersion) is still accepted', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: snapshotPayload({
      date: '2026-01-15T00:00:00.000Z', formulaVersion: undefined,
    }) });
    assert.equal(r.status, 201);
    assert.equal(r.body.formulaVersion, undefined);
  });

  await check('a retry with the SAME date upserts in place — idempotent, no duplicate', async () => {
    const before = await call('GET', '/', { token: tokenFor('u1') });
    const r = await call('POST', '/', { token: tokenFor('u1'), body: snapshotPayload() }); // same date as the first save
    assert.equal(r.status, 201);
    const after = await call('GET', '/', { token: tokenFor('u1') });
    assert.equal(after.body.length, before.body.length); // still 2, not 3
  });

  await check('a retry with an identical payload leaves formulaVersion unchanged (idempotent in value, not just count)', async () => {
    const r = await call('POST', '/', { token: tokenFor('u1'), body: snapshotPayload() });
    assert.equal(r.body.formulaVersion, 'navy-2026-09');
  });

  await check('account isolation: u2 sees no history at all, even though u1 has saved records', async () => {
    const r = await call('GET', '/', { token: tokenFor('u2') });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body, []);
  });

  await check('u2 saving their own record never touches u1\'s stored snapshot', async () => {
    await call('POST', '/', { token: tokenFor('u2'), body: snapshotPayload({
      date: '2026-02-01T00:00:00.000Z', bfPercent: 99.9, formulaVersion: 'different-user-version',
    }) });
    const u1History = await call('GET', '/', { token: tokenFor('u1') });
    assert(u1History.body.every((e) => e.bfPercent !== 99.9));
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
