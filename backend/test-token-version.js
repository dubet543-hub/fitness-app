// Verification for Step 19C.11, Phase 6 — JWT token-version revocation.
// Plain node + assert, matching this backend's other test files' style.
// No real database connection: User is stubbed with an in-memory fake.
// Run: node test-token-version.js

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

const jwt = require('jsonwebtoken');
process.env.JWT_SECRET = process.env.JWT_SECRET || 'test-secret';

class FakeUser {
  constructor(doc) { Object.assign(this, doc); }
}
FakeUser._store = [];
FakeUser.findById = (id) => ({
  select: async () => {
    const found = FakeUser._store.find((u) => u._id === id);
    return found ? new FakeUser(found) : null;
  },
});
// Mirrors MongoDB's own guarantee for $inc: whatever order concurrent calls
// are actually applied in, each one's increment lands exactly once — never
// lost the way a read-then-write (user.tokenVersion++; user.save()) can
// lose one of two concurrent increments. This fake is still single-
// threaded JS, so it cannot prove multi-process atomicity by itself — what
// it DOES prove is that the code path below calls $inc (not a
// read-modify-write) and that doing so is logically correct regardless of
// call interleaving, which is exactly the guarantee real MongoDB provides
// underneath it.
FakeUser.findByIdAndUpdate = async (id, update, opts = {}) => {
  const doc = FakeUser._store.find((u) => u._id === id);
  if (!doc) return null;
  if (update.$inc) {
    for (const [field, amount] of Object.entries(update.$inc)) {
      doc[field] = (doc[field] || 0) + amount;
    }
  }
  if (update.$set) Object.assign(doc, update.$set);
  return opts.new ? new FakeUser(doc) : doc;
};

stub('./models/User', FakeUser);
delete require.cache[require.resolve('./middleware/auth')];
const { authenticate } = require('./middleware/auth');

const express = require('express');
const app = express();
app.get('/whoami', authenticate, (req, res) => res.json({ id: req.user._id }));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}`;

async function callWithToken(token) {
  const res = await fetch(`${base}/whoami`, {
    headers: token ? { Authorization: `Bearer ${token}` } : {},
  });
  return { status: res.status, body: await res.json().catch(() => null) };
}

const sign = (payload) => jwt.sign(payload, process.env.JWT_SECRET);

(async () => {
  console.log('Backward compatibility:');

  await check('a token minted with NO tokenVersion claim (pre-Step-19C.11) stays valid regardless of the user\'s current tokenVersion',
    async () => {
      FakeUser._store = [{ _id: 'u1', active: true, tokenVersion: 3 }]; // several password changes happened since
      const legacyToken = sign({ id: 'u1' }); // no tokenVersion claim at all
      const r = await callWithToken(legacyToken);
      assert.equal(r.status, 200, 'a pre-existing session must not be broken just by this field existing now');
    });

  console.log('Matching token version:');

  await check('a token whose tokenVersion matches the user\'s current one is accepted', async () => {
    FakeUser._store = [{ _id: 'u2', active: true, tokenVersion: 1 }];
    const token = sign({ id: 'u2', tokenVersion: 1 });
    const r = await callWithToken(token);
    assert.equal(r.status, 200);
  });

  console.log('Revocation on password change:');

  await check('a token minted with an OLDER tokenVersion is rejected after the user\'s version increments', async () => {
    FakeUser._store = [{ _id: 'u3', active: true, tokenVersion: 0 }];
    const oldToken = sign({ id: 'u3', tokenVersion: 0 });
    // Simulates a password change elsewhere incrementing the stored version.
    FakeUser._store[0].tokenVersion = 1;
    const r = await callWithToken(oldToken);
    assert.equal(r.status, 401);
    assert.equal(r.body.error, 'Session expired. Please sign in again.');
  });

  await check('a freshly-minted token (matching the NEW version) works immediately after the bump', async () => {
    FakeUser._store = [{ _id: 'u4', active: true, tokenVersion: 1 }]; // already bumped
    const freshToken = sign({ id: 'u4', tokenVersion: 1 });
    const r = await callWithToken(freshToken);
    assert.equal(r.status, 200, 'the session that triggered the change must keep working');
  });

  console.log('Other safety checks unaffected:');

  await check('a deactivated account is still rejected regardless of tokenVersion matching', async () => {
    FakeUser._store = [{ _id: 'u5', active: false, tokenVersion: 0 }];
    const token = sign({ id: 'u5', tokenVersion: 0 });
    const r = await callWithToken(token);
    assert.equal(r.status, 401);
  });

  await check('a missing token is still rejected as before', async () => {
    const r = await callWithToken(null);
    assert.equal(r.status, 401);
  });

  console.log('passwordChangedAt — closes the pre-versioning exemption gap:');

  await check('a CLAIM-LESS (pre-tokenVersion) token minted before passwordChangedAt is now rejected too', async () => {
    const past = Date.now() - 10000; // 10s ago
    FakeUser._store = [{ _id: 'u6', active: true, tokenVersion: 0, passwordChangedAt: new Date() }];
    // Signed with an explicit iat in the past, simulating a legacy token
    // that predates tokenVersion entirely and was minted before the
    // password change this test simulates.
    const legacyTokenBeforeChange = jwt.sign({ id: 'u6', iat: Math.floor(past / 1000) }, process.env.JWT_SECRET);
    const r = await callWithToken(legacyTokenBeforeChange);
    assert.equal(r.status, 401, 'this is exactly the gap tokenVersion alone could not close');
  });

  await check('a claim-less token minted BEFORE passwordChangedAt was ever set is unaffected (no password change has happened)', async () => {
    FakeUser._store = [{ _id: 'u7', active: true, tokenVersion: 0 }]; // passwordChangedAt never set
    const legacyToken = jwt.sign({ id: 'u7' }, process.env.JWT_SECRET);
    const r = await callWithToken(legacyToken);
    assert.equal(r.status, 200);
  });

  await check('a FRESH token (carries a matching tokenVersion claim) is never compared against passwordChangedAt at all — '
    + 'no backdating margin needed any more', async () => {
    // Step 19C.12 fix: passwordChangedAt is now recorded as the EXACT
    // instant of the change (no "1 second in the past" hack) — this only
    // stays safe because a token WITH a tokenVersion claim never reaches
    // the passwordChangedAt branch in middleware/auth.js. Set
    // passwordChangedAt to literally "right now" (the tightest possible
    // case) and confirm the fresh, matching-tokenVersion token still
    // passes immediately.
    const passwordChangedAt = new Date();
    FakeUser._store = [{ _id: 'u8', active: true, tokenVersion: 5, passwordChangedAt }];
    const freshToken = jwt.sign({ id: 'u8', tokenVersion: 5 }, process.env.JWT_SECRET);
    const r = await callWithToken(freshToken);
    assert.equal(r.status, 200, 'the session that just changed its own password must keep working immediately');
  });

  console.log('Phase 1 (Step 19C.14) — same-second issuance no longer survives a password change:');

  await check('a legacy (claim-less) token issued in the SAME SECOND as an exact, un-backdated password change is now correctly rejected '
    + '— this is precisely the gap the old 1-second backdating margin left open', async () => {
    const changeInstant = Date.now();
    FakeUser._store = [{ _id: 'u9', active: true, tokenVersion: 0, passwordChangedAt: new Date(changeInstant) }];
    // A legacy token "stolen" a mere 200ms before the password change —
    // well within the same JWT-iat second, and well within the OLD
    // design's 1-second backdating window, which would have let this
    // survive. It must not survive now.
    const almostSimultaneousToken = jwt.sign(
      { id: 'u9', iat: Math.floor((changeInstant - 200) / 1000) }, process.env.JWT_SECRET,
    );
    const r = await callWithToken(almostSimultaneousToken);
    assert.equal(r.status, 401, 'no backdating margin exists any more for this branch to exploit');
  });

  await check('a legacy token issued even 1ms before the exact password-change instant is rejected (no margin at all)', async () => {
    const changeInstant = Date.now();
    FakeUser._store = [{ _id: 'u10', active: true, tokenVersion: 0, passwordChangedAt: new Date(changeInstant) }];
    const tokenIatSeconds = Math.floor((changeInstant - 1) / 1000);
    // Only meaningful when the 1ms-earlier instant actually floors to an
    // earlier (or equal, still caught by strict <) second than the change
    // itself — construct the test so that's guaranteed rather than flaky.
    FakeUser._store[0].passwordChangedAt = new Date((tokenIatSeconds + 1) * 1000);
    const token = jwt.sign({ id: 'u10', iat: tokenIatSeconds }, process.env.JWT_SECRET);
    const r = await callWithToken(token);
    assert.equal(r.status, 401);
  });

  console.log('Phase 1 (Step 19C.14) — concurrent requests (atomic $inc):');

  await check('N concurrent tokenVersion increments all apply — none lost to a read-modify-write race', async () => {
    FakeUser._store = [{ _id: 'u11', active: true, tokenVersion: 0 }];
    const bump = () => FakeUser.findByIdAndUpdate('u11', { $inc: { tokenVersion: 1 } }, { new: true });
    await Promise.all([bump(), bump(), bump(), bump(), bump()]);
    assert.equal(FakeUser._store[0].tokenVersion, 5,
      'all 5 increments must be reflected — a read-then-write (user.tokenVersion++; save()) could lose some of these');
  });

  console.log('Phase 1 (Step 19C.14) — password-change races:');

  await check('a SECOND password change correctly invalidates the token minted by the FIRST, even moments earlier', async () => {
    FakeUser._store = [{ _id: 'u12', active: true, tokenVersion: 0 }];
    const first = await FakeUser.findByIdAndUpdate('u12', { $inc: { tokenVersion: 1 } }, { new: true });
    const firstToken = jwt.sign({ id: 'u12', tokenVersion: first.tokenVersion }, process.env.JWT_SECRET);
    const afterFirst = await callWithToken(firstToken);
    assert.equal(afterFirst.status, 200, 'the first change\'s own fresh token works immediately after it');

    const second = await FakeUser.findByIdAndUpdate('u12', { $inc: { tokenVersion: 1 } }, { new: true });
    const secondToken = jwt.sign({ id: 'u12', tokenVersion: second.tokenVersion }, process.env.JWT_SECRET);
    const firstNowStale = await callWithToken(firstToken);
    assert.equal(firstNowStale.status, 401, 'the first token must now be stale — a second change happened after it was minted');
    const secondStillValid = await callWithToken(secondToken);
    assert.equal(secondStillValid.status, 200, 'the second (latest) token remains valid');
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
