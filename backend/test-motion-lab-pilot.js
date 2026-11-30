// Verification for Step 19C.11, Phase 3 — the admin-only Motion Lab pilot
// allowlist endpoint. Plain node + assert, synthetic data only.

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

let motionLabSettings = {
  motionLabGeneralRelease: false,
  motionLabPreviewEmails: ['playreview@solidcoreats.com'],
  motionLabCooldownDays: 14,
  updatedAt: new Date(),
  save: async function () {},
};
stub('./models/AppSettings', { motionLab: async () => motionLabSettings });

const auditLog = [];
stub('./utils/entitlements', { audit: async (...args) => { auditLog.push(args); } });

delete require.cache[require.resolve('./routes/motionLabPilot')];

const express = require('express');
const app = express();
app.use(express.json());
app.use((req, res, next) => { req.user = { _id: 'admin-1', role: 'admin' }; next(); });
app.use('/pilot', require('./routes/motionLabPilot'));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}/pilot`;

async function call(method, path, body) {
  const res = await fetch(`${base}${path}`, {
    method, headers: { 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  return { status: res.status, body: await res.json().catch(() => null) };
}

(async () => {
  console.log('Reading and adding pilot accounts:');

  await check('GET returns the existing allowlist, including the Play Store review email', async () => {
    const r = await call('GET', '/pilot-accounts');
    assert.equal(r.status, 200);
    assert.ok(r.body.pilotAccounts.includes('playreview@solidcoreats.com'));
  });

  await check('adding a new pilot email succeeds and preserves the existing review email', async () => {
    const r = await call('POST', '/pilot-accounts', { email: 'pilot-tester-1@example.com' });
    assert.equal(r.status, 200);
    assert.ok(r.body.pilotAccounts.includes('pilot-tester-1@example.com'));
    assert.ok(r.body.pilotAccounts.includes('playreview@solidcoreats.com'),
      'adding a pilot tester must never drop the existing review account');
  });

  await check('adding the same email twice is idempotent, not a duplicate entry', async () => {
    await call('POST', '/pilot-accounts', { email: 'pilot-tester-2@example.com' });
    await call('POST', '/pilot-accounts', { email: 'pilot-tester-2@example.com' });
    const r = await call('GET', '/pilot-accounts');
    assert.equal(r.body.pilotAccounts.filter((e) => e === 'pilot-tester-2@example.com').length, 1);
  });

  await check('an invalid email is rejected', async () => {
    const r = await call('POST', '/pilot-accounts', { email: 'not-an-email' });
    assert.equal(r.status, 400);
  });

  await check('emails are normalised (trimmed, lowercased)', async () => {
    await call('POST', '/pilot-accounts', { email: '  Mixed-Case@Example.com  ' });
    const r = await call('GET', '/pilot-accounts');
    assert.ok(r.body.pilotAccounts.includes('mixed-case@example.com'));
  });

  console.log('Removing pilot accounts:');

  await check('removing a pilot email succeeds and leaves everything else intact', async () => {
    await call('DELETE', '/pilot-accounts/pilot-tester-1@example.com');
    const r = await call('GET', '/pilot-accounts');
    assert.ok(!r.body.pilotAccounts.includes('pilot-tester-1@example.com'));
    assert.ok(r.body.pilotAccounts.includes('playreview@solidcoreats.com'));
  });

  await check('removing an email that is not present is a safe no-op', async () => {
    const r = await call('DELETE', '/pilot-accounts/never-added@example.com');
    assert.equal(r.status, 200);
  });

  console.log('General release is never touched by this endpoint:');

  await check('motionLabGeneralRelease stays false throughout — this endpoint only ever manages the allowlist', async () => {
    const r = await call('GET', '/pilot-accounts');
    assert.equal(r.body.motionLabGeneralRelease, false);
  });

  console.log('Audit trail:');

  await check('every add/remove is recorded in the audit log', async () => {
    const before = auditLog.length;
    await call('POST', '/pilot-accounts', { email: 'audited-pilot@example.com' });
    assert.equal(auditLog.length, before + 1);
    assert.equal(auditLog[auditLog.length - 1][2], 'motion_lab_pilot_account_added');
  });

  console.log('General release toggle:');

  await check('PUT /general-release rejects a non-boolean enabled value', async () => {
    const r = await call('PUT', '/general-release', { enabled: 'yes' });
    assert.equal(r.status, 400);
  });

  await check('PUT /general-release turns the holdback off, reflected on the next GET', async () => {
    const r = await call('PUT', '/general-release', { enabled: true });
    assert.equal(r.status, 200);
    assert.equal(r.body.motionLabGeneralRelease, true);
    const g = await call('GET', '/pilot-accounts');
    assert.equal(g.body.motionLabGeneralRelease, true);
  });

  await check('PUT /general-release is audited', async () => {
    const before = auditLog.length;
    await call('PUT', '/general-release', { enabled: false });
    assert.equal(auditLog.length, before + 1);
    assert.equal(auditLog[auditLog.length - 1][2], 'motion_lab_general_release_changed');
  });

  await check('PUT /general-release can turn the holdback back on', async () => {
    const r = await call('PUT', '/general-release', { enabled: false });
    assert.equal(r.status, 200);
    assert.equal(r.body.motionLabGeneralRelease, false);
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
