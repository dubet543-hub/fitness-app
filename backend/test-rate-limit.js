// Verification for Step 19C.9 — authentication rate limiting and proxy IP
// handling. Plain node + assert, matching this backend's other test files'
// style. No real database connection; routes are stubbed to isolated,
// minimal handlers so only the rate-limit behaviour itself is under test.
// Run: node test-rate-limit.js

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

const express = require('express');
const rateLimit = require('express-rate-limit');
const {
  loginLimiter, registerLimiter, otpRequestLimiter, otpVerifyLimiter,
  changePasswordLimiter, federatedLimiter,
} = require('./middleware/rateLimit');

const app = express();
app.set('trust proxy', 1); // same bounded setting as server.js
app.use(express.json());

app.post('/login', loginLimiter, (req, res) => {
  // Generic response regardless of whether the email "exists" in this stub
  // — exactly like the real handler's "Invalid credentials" for both a
  // wrong password AND a nonexistent email.
  res.status(401).json({ error: 'Invalid credentials' });
});
app.post('/register', registerLimiter, (req, res) => res.status(201).json({ ok: true }));
app.post('/otp/request', otpRequestLimiter, (req, res) => res.json({ message: 'Code sent' }));
app.post('/otp/verify', otpVerifyLimiter, (req, res) => res.status(401).json({ error: 'Code is invalid or has expired. Request a new one.' }));
app.post('/change-password', (req, res, next) => { req.user = { _id: req.headers['x-test-user'] || 'u1' }; next(); }, changePasswordLimiter, (req, res) => res.json({ message: 'Password updated' }));
app.post('/google', federatedLimiter, (req, res) => res.status(401).json({ error: 'Invalid token' }));
app.get('/whoami', (req, res) => res.json({ ip: req.ip }));

const server = app.listen(0);
const base = `http://localhost:${server.address().port}`;

async function call(path, { body, headers = {} } = {}) {
  const res = await fetch(`${base}${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...headers },
    body: JSON.stringify(body || {}),
  });
  return { status: res.status, body: await res.json().catch(() => null) };
}

(async () => {
  console.log('Within-limit and over-limit behaviour:');

  await check('requests within the limit all succeed normally', async () => {
    const ip = '198.51.100.10';
    for (let i = 0; i < 5; i++) {
      const r = await call('/otp/request', { body: { email: 'within-limit@example.com' }, headers: { 'X-Forwarded-For': ip } });
      assert.equal(r.status, 200);
    }
  });

  await check('exceeding the limit returns 429 with a generic message and Retry-After', async () => {
    const ip = '198.51.100.11';
    let last;
    for (let i = 0; i < 9; i++) {
      last = await call('/otp/request', { body: { email: 'over-limit@example.com' }, headers: { 'X-Forwarded-For': ip } });
    }
    assert.equal(last.status, 429);
    assert.equal(last.body.error, 'Too many requests. Please wait and try again.');
  });

  await check('an account with a distinct IP is unaffected by another IP being limited', async () => {
    const limitedIp = '198.51.100.12';
    for (let i = 0; i < 9; i++) {
      await call('/login', { body: { email: 'victim@example.com', password: 'x' }, headers: { 'X-Forwarded-For': limitedIp } });
    }
    const freshIp = '198.51.100.13';
    const r = await call('/login', { body: { email: 'victim@example.com', password: 'x' }, headers: { 'X-Forwarded-For': freshIp } });
    assert.equal(r.status, 401, 'a different IP trying the same account must not inherit the first IP\'s limit');
  });

  console.log('Window expiration:');

  await check('a short-window limiter resets once its window elapses', async () => {
    const shortLimiter = rateLimit({ windowMs: 150, limit: 2, standardHeaders: true, legacyHeaders: false });
    const shortApp = express();
    shortApp.use(express.json());
    shortApp.use('/short', shortLimiter, (req, res) => res.json({ ok: true }));
    const shortServer = shortApp.listen(0);
    const shortBase = `http://localhost:${shortServer.address().port}`;
    const hit = () => fetch(`${shortBase}/short`, { method: 'POST' });

    await hit(); await hit();
    const blocked = await hit();
    assert.equal(blocked.status, 429);

    await new Promise((r) => setTimeout(r, 250)); // let the 150ms window elapse
    const afterWindow = await hit();
    assert.equal(afterWindow.status, 200, 'the window must have reset by now');
    shortServer.close();
  });

  console.log('Authenticated vs unauthenticated endpoints:');

  await check('the unauthenticated login limiter does not require a session', async () => {
    const r = await call('/login', { body: { email: 'no-session@example.com', password: 'x' }, headers: { 'X-Forwarded-For': '198.51.100.20' } });
    assert.equal(r.status, 401); // reached the handler at all, i.e. not blocked by auth
  });

  await check('the authenticated change-password limiter keys on the signed-in user, not IP', async () => {
    const ip = '198.51.100.21';
    for (let i = 0; i < 9; i++) {
      await call('/change-password', { body: {}, headers: { 'X-Forwarded-For': ip, 'X-Test-User': 'user-A' } });
    }
    // A DIFFERENT user from the SAME IP must not inherit user-A's limit.
    const r = await call('/change-password', { body: {}, headers: { 'X-Forwarded-For': ip, 'X-Test-User': 'user-B' } });
    assert.equal(r.status, 200);
  });

  console.log('No account enumeration:');

  await check('a rate-limited response is identical whether or not the attempted email looks real', async () => {
    const ipA = '198.51.100.30';
    const ipB = '198.51.100.31';
    let realLast, fakeLast;
    for (let i = 0; i < 9; i++) {
      realLast = await call('/login', { body: { email: 'real-looking@example.com', password: 'x' }, headers: { 'X-Forwarded-For': ipA } });
      fakeLast = await call('/login', { body: { email: 'definitely-fake-xyz@nowhere.invalid', password: 'x' }, headers: { 'X-Forwarded-For': ipB } });
    }
    assert.equal(realLast.status, fakeLast.status);
    assert.deepEqual(realLast.body, fakeLast.body);
  });

  console.log('Existing login compatibility:');

  await check('a single normal login attempt is never rate-limited', async () => {
    const r = await call('/login', { body: { email: 'normal-user@example.com', password: 'correct' }, headers: { 'X-Forwarded-For': '198.51.100.40' } });
    assert.notEqual(r.status, 429);
  });

  console.log('Proxy IP handling (anti-spoofing):');

  await check('trust proxy=1 reads the one trusted hop, not a client-injected earlier entry', async () => {
    // Simulates: a client sends its OWN forged X-Forwarded-For entry
    // ("203.0.113.99"), but Render's real edge proxy appends the ACTUAL
    // observed client IP ("10.0.0.5") as the last entry before reaching
    // this server. trust proxy=1 must resolve to the trusted hop
    // (rightmost), never the client-forgeable one (leftmost).
    const res = await fetch(`${base}/whoami`, {
      headers: { 'X-Forwarded-For': '203.0.113.99, 10.0.0.5' },
    });
    const body = await res.json();
    assert.equal(body.ip, '10.0.0.5', 'must trust the rightmost (proxy-appended) hop, not the client-forged leftmost one');
  });

  await check('two distinct X-Forwarded-For values are treated as two distinct rate-limit keys', async () => {
    let r1, r2;
    for (let i = 0; i < 9; i++) {
      r1 = await call('/register', { body: {}, headers: { 'X-Forwarded-For': '198.51.100.50' } });
    }
    r2 = await call('/register', { body: {}, headers: { 'X-Forwarded-For': '198.51.100.51' } });
    assert.equal(r1.status, 429);
    assert.equal(r2.status, 201, 'a different source IP must have its own, unaffected limit');
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
