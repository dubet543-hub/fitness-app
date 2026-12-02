// Verification for the one-time legacy Body Composition recompute
// migration. Plain node + assert, same in-memory-stub harness as the rest
// of this session's backend tests. Run: node test-admin-body-comp-migration.js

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
  constructor(doc) { Object.assign(this, doc); }
}
FakeBodyComposition._store = [
  // Legacy record, valid male geometry — should be recomputed.
  { _id: 'r1', athlete: 'u1', isMale: true, weightKg: 80, heightCm: 180, neckCm: 38, abdomenCm: 90, bfPercent: 99, bfKg: 1, lbm: 1, smmPercent: 1, smi: 1, ffmi: 1 },
  // Legacy record, valid female geometry — should be recomputed.
  { _id: 'r2', athlete: 'u2', isMale: false, weightKg: 65, heightCm: 165, neckCm: 32, abdomenCm: 75, hipCm: 95, bfPercent: 0, bfKg: 0, lbm: 0, smmPercent: 0, smi: 0, ffmi: 0 },
  // Legacy record, INVALID geometry (abdomen <= neck for a man) — must be skipped, never fabricated.
  { _id: 'r3', athlete: 'u3', isMale: true, weightKg: 70, heightCm: 170, neckCm: 40, abdomenCm: 35, bfPercent: 50, bfKg: 5, lbm: 5, smmPercent: 5, smi: 5, ffmi: 5 },
  // Already-versioned record — must NEVER be touched by this migration.
  { _id: 'r4', athlete: 'u4', isMale: true, weightKg: 75, heightCm: 175, neckCm: 37, abdomenCm: 85, bfPercent: 12.3, bfKg: 9.2, lbm: 65.8, smmPercent: 40, smi: 9, ffmi: 21, formulaVersion: 'navy-2026-09' },
];
FakeBodyComposition.find = async (q) => {
  if (q.formulaVersion && q.formulaVersion.$exists === false) {
    return FakeBodyComposition._store.filter((d) => d.formulaVersion === undefined);
  }
  return FakeBodyComposition._store;
};
FakeBodyComposition.updateOne = async (filter, update) => {
  const doc = FakeBodyComposition._store.find((d) => d._id === filter._id);
  if (doc) Object.assign(doc, update.$set);
};

stub('./models/BodyComposition', FakeBodyComposition);
const auditLog = [];
stub('./utils/entitlements', { audit: async (...args) => { auditLog.push(args); } });
delete require.cache[require.resolve('./routes/adminBodyCompositionMigration')];

const express = require('express');
const app = express();
app.use(express.json());
app.use((req, res, next) => { req.user = { _id: 'admin-1', role: 'admin' }; next(); });
app.use('/admin', require('./routes/adminBodyCompositionMigration'));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}/admin`;

async function call(body) {
  const res = await fetch(`${base}/body-composition/recompute-legacy`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body || {}),
  });
  return { status: res.status, body: await res.json() };
}

(async () => {
  console.log('Dry run (default):');

  await check('dry run reports the plan without writing anything', async () => {
    const r = await call({});
    assert.equal(r.status, 200);
    assert.equal(r.body.dryRun, true);
    assert.equal(r.body.totalLegacyRecords, 3); // r1, r2, r3 — r4 already versioned
    assert.equal(r.body.wouldUpdate, 2); // r1, r2
    assert.equal(r.body.wouldSkip, 1); // r3, invalid geometry
  });

  await check('a dry run never touches the store', async () => {
    const r1 = FakeBodyComposition._store.find((d) => d._id === 'r1');
    assert.equal(r1.bfPercent, 99); // still the stale placeholder, untouched
  });

  await check('the already-versioned record is never included in the legacy set', async () => {
    const r = await call({});
    const ids = r.body.sample.map((s) => s.id);
    assert(!ids.includes('r4'));
  });

  console.log('Confirmed run:');

  await check('confirm:true actually recomputes and writes the valid records', async () => {
    const before = auditLog.length;
    const r = await call({ confirm: true });
    assert.equal(r.status, 200);
    assert.equal(r.body.dryRun, false);
    assert.equal(r.body.updated, 2);
    assert.equal(r.body.skipped, 1);

    const r1 = FakeBodyComposition._store.find((d) => d._id === 'r1');
    assert(r1.bfPercent > 2 && r1.bfPercent < 50 && r1.bfPercent !== 99, 'r1 bfPercent must be the real recomputed value, not the stale placeholder');
    assert.equal(r1.formulaVersion, 'navy-2026-09');

    assert.equal(auditLog.length, before + 1);
  });

  await check('the invalid-geometry record is left completely untouched, never fabricated', async () => {
    const r3 = FakeBodyComposition._store.find((d) => d._id === 'r3');
    assert.equal(r3.bfPercent, 50); // unchanged
    assert.equal(r3.formulaVersion, undefined); // never tagged as versioned — it was never actually recomputed
  });

  await check('the already-versioned record r4 is still untouched after a confirmed run', async () => {
    const r4 = FakeBodyComposition._store.find((d) => d._id === 'r4');
    assert.equal(r4.bfPercent, 12.3);
  });

  await check('re-running after confirm finds nothing left to migrate', async () => {
    const r = await call({});
    assert.equal(r.body.totalLegacyRecords, 1); // only r3 (the invalid-geometry one) remains unversioned
    assert.equal(r.body.wouldUpdate, 0);
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
