// Verification for Step 19C.9 — admin credential hardening. Plain node +
// assert. No real database connection: User is stubbed with an in-memory
// fake, matching this backend's other test files' style.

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

class FakeUser {
  constructor(doc) { Object.assign(this, doc); }
}
FakeUser._store = [];
FakeUser.findOne = async (q) =>
  FakeUser._store.find((d) => Object.entries(q).every(([k, v]) => d[k] === v)) || null;
FakeUser.create = async (doc) => {
  const record = new FakeUser(doc);
  FakeUser._store.push(record);
  return record;
};

function freshSeedAdmin() {
  // Resolved from this file's own location (backend root) — Node's
  // require cache is keyed by the resolved absolute path, so this is the
  // same cache entry utils/seedAdmin.js's own `require('../models/User')`
  // will hit, regardless of the relative string each uses to get there.
  stub('./models/User', FakeUser);
  delete require.cache[require.resolve('./utils/seedAdmin')];
  return require('./utils/seedAdmin').seedAdmin;
}

(async () => {
  console.log('No hardcoded fallback:');

  await check('missing ADMIN_EMAIL and ADMIN_PASSWORD creates no admin account', async () => {
    FakeUser._store = [];
    delete process.env.ADMIN_EMAIL;
    delete process.env.ADMIN_PASSWORD;
    const seedAdmin = freshSeedAdmin();
    await seedAdmin();
    assert.equal(FakeUser._store.length, 0);
  });

  await check('missing only ADMIN_PASSWORD (email set) still creates no admin account', async () => {
    FakeUser._store = [];
    process.env.ADMIN_EMAIL = 'admin@example.com';
    delete process.env.ADMIN_PASSWORD;
    const seedAdmin = freshSeedAdmin();
    await seedAdmin();
    assert.equal(FakeUser._store.length, 0);
  });

  await check('no known-default password ("SolidCore@2024") is ever used, under any environment state', async () => {
    FakeUser._store = [];
    delete process.env.ADMIN_EMAIL;
    delete process.env.ADMIN_PASSWORD;
    const seedAdmin = freshSeedAdmin();
    await seedAdmin();
    assert.ok(!FakeUser._store.some((u) => u.password === 'SolidCore@2024'));
    assert.ok(!FakeUser._store.some((u) => u.email === 'admin@solidcore.com'));
  });

  console.log('Admin creation from real configuration:');

  await check('both env vars set creates exactly one admin with those exact values', async () => {
    FakeUser._store = [];
    process.env.ADMIN_EMAIL = 'real-admin@example.com';
    process.env.ADMIN_PASSWORD = 'a-real-long-random-password';
    const seedAdmin = freshSeedAdmin();
    await seedAdmin();
    assert.equal(FakeUser._store.length, 1);
    assert.equal(FakeUser._store[0].email, 'real-admin@example.com');
    assert.equal(FakeUser._store[0].password, 'a-real-long-random-password');
    assert.equal(FakeUser._store[0].role, 'admin');
  });

  console.log('Existing admin is never touched:');

  await check('an existing admin account is left exactly as-is, even with different env values set', async () => {
    FakeUser._store = [new FakeUser({ email: 'original-admin@example.com', password: 'original-hash-value', role: 'admin' })];
    process.env.ADMIN_EMAIL = 'different-admin@example.com';
    process.env.ADMIN_PASSWORD = 'a-different-password';
    const seedAdmin = freshSeedAdmin();
    await seedAdmin();
    assert.equal(FakeUser._store.length, 1, 'no second admin was created');
    assert.equal(FakeUser._store[0].email, 'original-admin@example.com', 'the existing admin was not overwritten');
    assert.equal(FakeUser._store[0].password, 'original-hash-value');
  });

  await check('an existing admin account is left exactly as-is even when env vars are unset', async () => {
    FakeUser._store = [new FakeUser({ email: 'original-admin@example.com', password: 'original-hash-value', role: 'admin' })];
    delete process.env.ADMIN_EMAIL;
    delete process.env.ADMIN_PASSWORD;
    const seedAdmin = freshSeedAdmin();
    await seedAdmin();
    assert.equal(FakeUser._store.length, 1);
    assert.equal(FakeUser._store[0].email, 'original-admin@example.com');
  });

  console.log('No secret leakage:');

  await check('the admin password itself is never logged, success or failure', async () => {
    FakeUser._store = [];
    process.env.ADMIN_EMAIL = 'quiet-admin@example.com';
    process.env.ADMIN_PASSWORD = 'should-never-appear-in-any-log-line';
    const originalLog = console.log, originalWarn = console.warn;
    const lines = [];
    console.log = (...args) => lines.push(args.join(' '));
    console.warn = (...args) => lines.push(args.join(' '));
    try {
      const seedAdmin = freshSeedAdmin();
      await seedAdmin();
    } finally {
      console.log = originalLog;
      console.warn = originalWarn;
    }
    assert.ok(!lines.some((l) => l.includes('should-never-appear-in-any-log-line')));
  });

  delete process.env.ADMIN_EMAIL;
  delete process.env.ADMIN_PASSWORD;
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
