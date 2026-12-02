// Verification for the app-version compare/check utility and the public
// GET /api/app-version endpoint. Plain node + assert.
// Run: node test-app-version.js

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

const { compareVersions, checkVersion } = require('./utils/appVersion');

console.log('compareVersions (pure):');
check('equal versions compare equal', () => assert.equal(compareVersions('1.0.1', '1.0.1'), 0));
check('1.0.0 < 1.0.1', () => assert.equal(compareVersions('1.0.0', '1.0.1'), -1));
check('1.1.0 > 1.0.9', () => assert.equal(compareVersions('1.1.0', '1.0.9'), 1));
check('short form "1.0" == "1.0.0"', () => assert.equal(compareVersions('1.0', '1.0.0'), 0));
check('"2" > "1.9.9"', () => assert.equal(compareVersions('2', '1.9.9'), 1));

console.log('checkVersion (pure):');
check('blank config never flags anything', () => {
  const r = checkVersion('1.0.0', { appVersionLatest: '', appVersionMinimum: '' });
  assert.equal(r.updateAvailable, false);
  assert.equal(r.updateRequired, false);
});
check('below latest but above minimum: soft nudge only', () => {
  const r = checkVersion('1.0.0', { appVersionLatest: '1.0.1', appVersionMinimum: '0.9.0' });
  assert.equal(r.updateAvailable, true);
  assert.equal(r.updateRequired, false);
});
check('below minimum: hard block', () => {
  const r = checkVersion('0.5.0', { appVersionLatest: '1.0.1', appVersionMinimum: '1.0.0' });
  assert.equal(r.updateAvailable, true);
  assert.equal(r.updateRequired, true);
});
check('at or above latest: nothing flagged', () => {
  const r = checkVersion('1.0.1', { appVersionLatest: '1.0.1', appVersionMinimum: '1.0.0' });
  assert.equal(r.updateAvailable, false);
  assert.equal(r.updateRequired, false);
});

console.log('\nGET /api/app-version:');

let settings = { appVersionLatest: '1.0.1', appVersionMinimum: '1.0.0', appVersionMessage: 'Please update', updatedAt: new Date(), save: async function () {} };
stub('./models/AppSettings', { appVersion: async () => settings });
delete require.cache[require.resolve('./routes/appVersion')];

const express = require('express');
const app = express();
app.use(express.json());
app.use('/api/app-version', require('./routes/appVersion'));
const server = app.listen(0);
const base = `http://localhost:${server.address().port}/api/app-version`;

(async () => {
  await check('no auth required, reachable before sign-in', async () => {
    const res = await fetch(`${base}?current=0.5.0`);
    assert.equal(res.status, 200);
    const body = await res.json();
    assert.equal(body.updateRequired, true);
  });

  await check('a current client gets no flags', async () => {
    const res = await fetch(`${base}?current=1.0.1`);
    const body = await res.json();
    assert.equal(body.updateAvailable, false);
    assert.equal(body.updateRequired, false);
  });

  await check('missing current param defaults to treating it as very old, never crashes', async () => {
    const res = await fetch(base);
    assert.equal(res.status, 200);
    const body = await res.json();
    assert.equal(body.updateRequired, true);
  });

  server.close();
  console.log(`\n${passed} check(s) passed.`);
  if (process.exitCode) console.error('\nSOME CHECKS FAILED.');
})();
