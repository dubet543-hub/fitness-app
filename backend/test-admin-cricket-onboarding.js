// Verification for the admin cricket-onboarding gate toggle. Plain node +
// assert, same stubbing style as test-motion-lab-pilot.js.
// Run: node test-admin-cricket-onboarding.js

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

let settings = { cricketOnboardingGateEnabled: false, updatedAt: new Date(), save: async function () {} };
stub('./models/AppSettings', { cricketOnboarding: async () => settings });

const auditLog = [];
stub('./utils/entitlements', { audit: async (...args) => { auditLog.push(args); } });

delete require.cache[require.resolve('./routes/adminCricketOnboarding')];

const express = require('express');
const app = express();
app.use(express.json());
app.use((req, res, next) => { req.user = { _id: 'admin-1', role: 'admin' }; next(); });
app.use('/admin', require('./routes/adminCricketOnboarding'));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}/admin`;

async function call(method, path, body) {
  const res = await fetch(`${base}${path}`, {
    method, headers: { 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  return { status: res.status, body: await res.json().catch(() => null) };
}

(async () => {
  console.log('GET /cricket-onboarding:');

  await check('defaults to disabled', async () => {
    const r = await call('GET', '/cricket-onboarding');
    assert.equal(r.status, 200);
    assert.equal(r.body.cricketOnboardingGateEnabled, false);
  });

  console.log('PUT /cricket-onboarding:');

  await check('rejects a non-boolean enabled value', async () => {
    const r = await call('PUT', '/cricket-onboarding', { enabled: 'yes' });
    assert.equal(r.status, 400);
  });

  await check('enables the gate, reflected on the next GET', async () => {
    const r = await call('PUT', '/cricket-onboarding', { enabled: true });
    assert.equal(r.status, 200);
    assert.equal(r.body.cricketOnboardingGateEnabled, true);
    const g = await call('GET', '/cricket-onboarding');
    assert.equal(g.body.cricketOnboardingGateEnabled, true);
  });

  await check('change is audited', async () => {
    const before = auditLog.length;
    await call('PUT', '/cricket-onboarding', { enabled: false });
    assert.equal(auditLog.length, before + 1);
    assert.equal(auditLog[auditLog.length - 1][2], 'cricket_onboarding_gate_changed');
  });

  await check('can disable the gate again', async () => {
    const r = await call('PUT', '/cricket-onboarding', { enabled: false });
    assert.equal(r.status, 200);
    assert.equal(r.body.cricketOnboardingGateEnabled, false);
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
