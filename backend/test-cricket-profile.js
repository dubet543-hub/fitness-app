// Verification for Step 22 — mandatory Cricket Player Details: the User
// schema extension, server-side profileComplete computation (never a
// client-supplied boolean), and PUT /api/auth/cricket-profile's
// validation. Plain node + assert, matching this backend's other test
// files' style. No real database connection: User is stubbed with an
// in-memory fake that reuses the REAL exported constants/helpers from
// models/User.js, so this test is actually exercising the real
// completion/age logic, not a re-implementation of it.
// Run: node test-cricket-profile.js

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

// Grab the REAL constants/helpers before models/User.js is ever stubbed,
// so FakeUser's completion logic is the actual production logic, not a
// hand-copied duplicate that could silently drift from it.
const RealUser = require('./models/User');
const { CRICKET_ROLES, BATTING_STYLES, BOWLING_STYLES, PLAYING_LEVELS, GENDERS, DOMINANT_HANDS, ageOn, isCricketProfileComplete } = RealUser;

class FakeUser {
  constructor(doc) {
    Object.assign(this, { active: true, tokenVersion: 0, cricketProfile: null }, doc);
  }
  async save() {
    const idx = FakeUser._store.findIndex((u) => u._id === this._id);
    if (idx === -1) FakeUser._store.push(this); else FakeUser._store[idx] = this;
    return this;
  }
  async comparePassword(candidate) { return candidate === this._plainPassword; }
  cricketProfileComplete() { return isCricketProfileComplete(this.cricketProfile); }
  toJSON() {
    const { password, _plainPassword, save, comparePassword, cricketProfileComplete, toJSON, ...rest } = this;
    return { ...rest, profileComplete: this.cricketProfileComplete() };
  }
}
FakeUser._store = [];
FakeUser.CRICKET_ROLES = CRICKET_ROLES;
FakeUser.BATTING_STYLES = BATTING_STYLES;
FakeUser.BOWLING_STYLES = BOWLING_STYLES;
FakeUser.PLAYING_LEVELS = PLAYING_LEVELS;
FakeUser.GENDERS = GENDERS;
FakeUser.DOMINANT_HANDS = DOMINANT_HANDS;
FakeUser.ageOn = ageOn;
// Mirrors Mongoose's query API closely enough for both real call shapes in
// this codebase: `await User.findById(id)` directly (routes/auth.js's new
// endpoint) and `await User.findById(id).select('-password')`
// (middleware/auth.js) — a real Mongoose Query is thenable AND chainable,
// so this needs to support both without awaiting twice.
FakeUser.findById = (id) => {
  const resolve = async () => FakeUser._store.find((u) => u._id === id) || null;
  return { select: () => resolve(), then: (res, rej) => resolve().then(res, rej) };
};
FakeUser.findOne = async (q) => {
  if (q?.email) return FakeUser._store.find((u) => u.email === q.email) || null;
  return null;
};
FakeUser.create = async (doc) => {
  const user = new FakeUser({ _id: `u${FakeUser._store.length + 1}`, ...doc, _plainPassword: doc.password });
  FakeUser._store.push(user);
  return user;
};

stub('./models/User', FakeUser);
// /register also starts a free trial — not what this file is testing, so
// reduced to a no-op rather than dragging in Subscription/AppSettings too.
stub('./utils/entitlements', { startTrial: async () => {} });
// The rollout gate (Step 22) — ON by default here so this file actually
// exercises profileComplete's real gating behaviour; routes/auth.js's
// userPayload() forces profileComplete: true for everyone while this is
// off, which would make every assertion below meaningless. Mutable so one
// test can flip it off and verify that specific behaviour directly.
const gateState = { cricketOnboardingGateEnabled: true };
stub('./models/AppSettings', { cricketOnboarding: async () => gateState });
delete require.cache[require.resolve('./middleware/auth')];
delete require.cache[require.resolve('./routes/auth')];
const authRoutes = require('./routes/auth');

const express = require('express');
const app = express();
app.use(express.json());
app.use('/', authRoutes);
const server = app.listen(0);
const base = `http://localhost:${server.address().port}`;

const call = async (method, path, body, token) => {
  const res = await fetch(`${base}${path}`, {
    method,
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  return { status: res.status, body: await res.json() };
};

const VALID_PROFILE = {
  fullName: 'Vinay Manwatkar',
  dateOfBirth: '2000-05-15',
  mobileNumber: '+91 98765 43210',
  city: 'Mumbai',
  state: 'Maharashtra',
  primaryRole: 'Batsman',
  battingStyle: 'Right-Handed',
  bowlingStyle: 'Does Not Bowl',
  playingLevel: 'Academy/Club',
  privacyAcknowledged: true,
};

(async () => {
  console.log('Registration response shape:');

  let r = await call('POST', '/register', { name: 'Test Player', email: 'player1@test.com', password: 'Test1234!' });
  let token;
  await check('a fresh registration has profileComplete: false (no cricket profile yet)', () => {
    assert.equal(r.status, 201);
    assert.equal(r.body.user.profileComplete, false);
    assert.equal(r.body.user.cricketProfile, null);
    token = r.body.token;
  });

  console.log('PUT /cricket-profile validation:');

  await check('rejects a request with no fields at all, listing every missing required field', async () => {
    const res = await call('PUT', '/cricket-profile', {}, token);
    assert.equal(res.status, 400);
    for (const f of ['fullName', 'dateOfBirth', 'mobileNumber', 'city', 'state', 'primaryRole', 'battingStyle', 'bowlingStyle', 'playingLevel', 'privacyAcknowledged']) {
      assert.ok(res.body.fields[f], `expected an error for ${f}`);
    }
  });

  await check('rejects an invalid enum value with a clear message, not a generic 500', async () => {
    const res = await call('PUT', '/cricket-profile', { ...VALID_PROFILE, primaryRole: 'Wicketkeeper' }, token);
    assert.equal(res.status, 400);
    assert.ok(res.body.fields.primaryRole.includes('Batsman'));
  });

  await check('rejects a future date of birth', async () => {
    const res = await call('PUT', '/cricket-profile', { ...VALID_PROFILE, dateOfBirth: '2099-01-01' }, token);
    assert.equal(res.status, 400);
    assert.ok(res.body.fields.dateOfBirth);
  });

  await check('rejects an unacceptably short mobile number', async () => {
    const res = await call('PUT', '/cricket-profile', { ...VALID_PROFILE, mobileNumber: '12345' }, token);
    assert.equal(res.status, 400);
    assert.ok(res.body.fields.mobileNumber);
  });

  await check('rejects privacyAcknowledged: false even with every other field valid', async () => {
    const res = await call('PUT', '/cricket-profile', { ...VALID_PROFILE, privacyAcknowledged: false }, token);
    assert.equal(res.status, 400);
    assert.ok(res.body.fields.privacyAcknowledged);
  });

  console.log('Rollout gate (default off = zero behaviour change):');

  await check('while the gate is off, profileComplete is true even with no cricket profile data at all', async () => {
    gateState.cricketOnboardingGateEnabled = false;
    try {
      const r3 = await call('POST', '/register', { name: 'Gate Off Player', email: 'gateoff@test.com', password: 'Test1234!' });
      assert.equal(r3.body.user.profileComplete, true,
        'the gate defaulting off must mean nobody is blocked, regardless of actual cricket-profile completeness');
      assert.equal(r3.body.user.cricketProfile, null, 'the underlying data is still absent — only the GATE is bypassed');
    } finally {
      gateState.cricketOnboardingGateEnabled = true; // restore for every test after this one
    }
  });

  console.log('Minor / guardian consent:');

  const today = new Date();
  const minorDob = new Date(today.getFullYear() - 15, today.getMonth(), today.getDate()).toISOString().slice(0, 10);

  await check('a 15-year-old is rejected without guardian consent', async () => {
    const res = await call('PUT', '/cricket-profile', { ...VALID_PROFILE, dateOfBirth: minorDob }, token);
    assert.equal(res.status, 400);
    assert.ok(res.body.fields.guardianConsentAcknowledged);
  });

  await check('a 15-year-old WITH guardian consent is accepted', async () => {
    const res = await call('PUT', '/cricket-profile',
      { ...VALID_PROFILE, dateOfBirth: minorDob, guardianConsentAcknowledged: true }, token);
    assert.equal(res.status, 200);
    assert.equal(res.body.user.profileComplete, true);
  });

  console.log('Successful save:');

  await check('a fully valid adult profile is accepted and profileComplete becomes true', async () => {
    const res = await call('PUT', '/cricket-profile', VALID_PROFILE, token);
    assert.equal(res.status, 200);
    assert.equal(res.body.user.profileComplete, true);
    assert.equal(res.body.user.cricketProfile.primaryRole, 'Batsman');
  });

  await check('GET /me reflects the saved profile and profileComplete: true', async () => {
    const res = await call('GET', '/me', null, token);
    assert.equal(res.status, 200);
    assert.equal(res.body.profileComplete, true);
    assert.equal(res.body.cricketProfile.city, 'Mumbai');
  });

  await check('GET /me returns "id", not Mongo\'s native "_id" — regression guard for a pre-existing bug this '
    + 'phase found: ApiUser.fromJson(json["id"]) was silently throwing on every call to this endpoint and '
    + 'falling back to a stale local cache, since this route used to return the raw document (`_id`) while '
    + 'every other auth response already used `id`', async () => {
    const res = await call('GET', '/me', null, token);
    assert.equal(typeof res.body.id, 'string', '"id" must be present and a string');
    assert.equal(res.body._id, undefined, '"_id" must not leak through — every other auth response already omits it');
  });

  console.log('Ownership — cannot write another account\'s profile:');

  await check('the endpoint always writes the CALLER\'s own account, never one named in the body', async () => {
    const r2 = await call('POST', '/register', { name: 'Other Player', email: 'player2@test.com', password: 'Test1234!' });
    const otherToken = r2.body.token;
    const otherId = r2.body.user.id;

    // Even if a client tried to smuggle a different id/athlete reference
    // into the body, the handler never reads one — it always resolves
    // req.user._id from the authenticated token.
    await call('PUT', '/cricket-profile', { ...VALID_PROFILE, _id: 'u1', athleteId: 'u1' }, otherToken);

    const original = await call('GET', '/me', null, token);
    assert.equal(original.body.id, 'u1');
    assert.equal(original.body.cricketProfile.city, 'Mumbai', 'the first account\'s own profile must be untouched');

    const other = await call('GET', '/me', null, otherToken);
    assert.equal(other.body.id, otherId, 'the second account\'s own id is unaffected by the smuggled _id');
  });

  console.log('Login response shape:');

  await check('logging back in reflects the now-complete profile', async () => {
    const res = await call('POST', '/login', { email: 'player1@test.com', password: 'Test1234!' });
    assert.equal(res.status, 200);
    assert.equal(res.body.user.profileComplete, true);
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
