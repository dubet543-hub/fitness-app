// Verification for the SERVER-SIDE enforcement of Step 22's mandatory
// Cricket Player Details gate (middleware/cricketOnboarding.js) — the piece
// that stops the gate from being just a Flutter-navigation convention. An
// incomplete profile must be rejected by the API itself, not only by the
// app choosing not to show a "Continue" button, so a deep link, a restart,
// or a hand-crafted request can never reach a protected route either.
// Plain node + assert, no real database — User/AppSettings are stubbed with
// lightweight fakes that reuse the REAL exported completion logic from
// models/User.js, same convention as test-cricket-profile.js.
// Run: node test-cricket-onboarding-enforcement.js

const assert = require('assert');
const jwt = require('jsonwebtoken');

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

const RealUser = require('./models/User');
const { isCricketProfileComplete } = RealUser;

const COMPLETE_PROFILE = {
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

class FakeUser {
  constructor(doc) { Object.assign(this, doc); }
  cricketProfileComplete() { return isCricketProfileComplete(this.cricketProfile); }
}
FakeUser._store = [];
FakeUser.findById = (id) => {
  const resolve = async () => FakeUser._store.find((u) => u._id === id) || null;
  return { select: () => resolve(), then: (res, rej) => resolve().then(res, rej) };
};

stub('./models/User', FakeUser);

// Mutable gate state — mirrors AppSettings.cricketOnboarding()'s real shape.
const gateState = { cricketOnboardingGateEnabled: false };
stub('./models/AppSettings', { cricketOnboarding: async () => gateState });

delete require.cache[require.resolve('./middleware/auth')];
delete require.cache[require.resolve('./middleware/cricketOnboarding')];
const { authenticate } = require('./middleware/auth');
const { requireCricketProfileComplete } = require('./middleware/cricketOnboarding');

const express = require('express');
const app = express();
app.use(express.json());
app.use('/protected', authenticate, requireCricketProfileComplete, (req, res) => {
  res.json({ ok: true });
});
const server = app.listen(0);
const base = `http://localhost:${server.address().port}`;

const call = async (token) => {
  const res = await fetch(`${base}/protected`, {
    headers: token ? { Authorization: `Bearer ${token}` } : {},
  });
  return { status: res.status, body: await res.json() };
};

const tokenFor = (user) => jwt.sign({ id: user._id, tokenVersion: user.tokenVersion ?? 0 }, process.env.JWT_SECRET);

function makeUser({ id, role = 'athlete', cricketProfile = null }) {
  const u = new FakeUser({ _id: id, active: true, tokenVersion: 0, role, cricketProfile });
  FakeUser._store.push(u);
  return u;
}

(async () => {
  console.log('Gate OFF (default) — zero behaviour change regardless of profile state:');

  await check('an athlete with NO cricket profile at all still reaches the route when the gate is off', async () => {
    const u = makeUser({ id: 'u-off-1', cricketProfile: null });
    const res = await call(tokenFor(u));
    assert.equal(res.status, 200);
    assert.deepEqual(res.body, { ok: true });
  });

  console.log('Gate ON — incomplete profile is rejected server-side:');
  gateState.cricketOnboardingGateEnabled = true;

  await check('an athlete with no cricket profile gets 403 PROFILE_INCOMPLETE, not the route response', async () => {
    const u = makeUser({ id: 'u-on-1', cricketProfile: null });
    const res = await call(tokenFor(u));
    assert.equal(res.status, 403);
    assert.equal(res.body.code, 'PROFILE_INCOMPLETE');
  });

  await check('an athlete with a PARTIAL cricket profile (missing a required field) still gets 403', async () => {
    const { playingLevel, ...partial } = COMPLETE_PROFILE;
    const u = makeUser({ id: 'u-on-2', cricketProfile: partial });
    const res = await call(tokenFor(u));
    assert.equal(res.status, 403);
    assert.equal(res.body.code, 'PROFILE_INCOMPLETE');
  });

  await check('a minor profile missing guardian consent gets 403, even with every other field present', async () => {
    const u = makeUser({
      id: 'u-on-3',
      cricketProfile: { ...COMPLETE_PROFILE, dateOfBirth: '2015-01-01', guardianConsentAcknowledged: false },
    });
    const res = await call(tokenFor(u));
    assert.equal(res.status, 403);
  });

  console.log('Gate ON — a genuinely complete profile passes through:');

  await check('an athlete with every required field (and consent) reaches the real route', async () => {
    const u = makeUser({ id: 'u-on-4', cricketProfile: COMPLETE_PROFILE });
    const res = await call(tokenFor(u));
    assert.equal(res.status, 200);
    assert.deepEqual(res.body, { ok: true });
  });

  console.log('Gate ON — admin bypass (consistent with requireFeature\'s own admin bypass):');

  await check('an admin with NO cricket profile at all is never blocked by this gate', async () => {
    const u = makeUser({ id: 'u-admin-1', role: 'admin', cricketProfile: null });
    const res = await call(tokenFor(u));
    assert.equal(res.status, 200);
  });

  console.log('Unauthenticated requests are still rejected by authenticate() itself, not silently let through:');

  await check('no token at all → 401, never reaches the cricket-profile check', async () => {
    const res = await call(null);
    assert.equal(res.status, 401);
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
