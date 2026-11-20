// Step 20B, Phase 2 — index READINESS verification, not an assumption.
//
// Declaring `schema.index(...)` only *schedules* an index build the first
// time a model is used against a given database; it does not prove the
// build actually finished or that the index came out with the right shape
// (keys, uniqueness). On a brand-new staging database this matters more
// than usual: MotionLabCooldown's unique {athlete,tool} index and
// MotionLabAssessment's unique {athlete,idempotencyKey} index are what
// actually PREVENT duplicate cooldown locks / duplicate assessment saves —
// if either failed to build (bad permissions, a race, a typo), Mongo would
// silently accept duplicates instead of erroring, and nothing else in this
// codebase would catch that.
//
// This script is read-only: it waits for each model's own index build to
// finish (Model.init()), then reads back the real indexes MongoDB actually
// has (collection.indexes()) and compares them against what each schema
// declares. It creates no data, modifies no documents, and never prints
// MONGODB_URI or any credential — only the resolved database name (same
// convention as server.js's own startup log, Step 19C.14).
//
// Usage: MONGODB_URI='<staging connection string>' node scripts/verify-staging-indexes.js

require('dotenv').config();
const mongoose = require('mongoose');

const MODELS = [
  require('../models/User'),
  require('../models/AppSettings'),
  require('../models/BodyComposition'),
  require('../models/MotionLabAssessment'),
  require('../models/MotionLabCooldown'),
  require('../models/MotionLabMigrationAudit'),
  require('../models/OtpCode'),
  require('../models/PaymentOrder'),
  require('../models/Plan'),
  require('../models/Subscription'),
  require('../models/SubscriptionAudit'),
  require('../models/TrainingSession'),
];

// What each model's own schema declares (kept here, independent of the
// live schema object, so this script is itself checking against a
// hand-verified expectation — not just echoing back whatever Mongoose
// currently thinks the schema says).
const EXPECTED = {
  User: [
    { key: { email: 1 }, unique: true },
    { key: { googleId: 1 }, unique: true, sparse: true },
    { key: { appleId: 1 }, unique: true, sparse: true },
  ],
  AppSettings: [{ key: { key: 1 }, unique: true }],
  BodyComposition: [{ key: { athlete: 1, date: -1 } }],
  MotionLabAssessment: [
    { key: { athlete: 1, idempotencyKey: 1 }, unique: true },
    { key: { athlete: 1, tool: 1, assessedAt: -1 } },
  ],
  MotionLabCooldown: [{ key: { athlete: 1, tool: 1 }, unique: true }],
  MotionLabMigrationAudit: [{ key: { athlete: 1, tool: 1, createdAt: -1 } }],
  OtpCode: [
    { key: { email: 1 }, unique: true },
    { key: { expiresAt: 1 }, expireAfterSeconds: 0 },
  ],
  PaymentOrder: [{ key: { orderId: 1 }, unique: true }],
  Plan: [
    { key: { key: 1 }, unique: true },
    { key: { appleProductId: 1 }, unique: true, sparse: true },
  ],
  Subscription: [{ key: { user: 1 }, unique: true }],
  SubscriptionAudit: [{ key: { user: 1, createdAt: -1 } }],
  TrainingSession: [{ key: { athlete: 1, date: -1 } }, { key: { date: -1 } }],
};

function keysMatch(actualKey, expectedKey) {
  const ak = Object.keys(actualKey);
  const ek = Object.keys(expectedKey);
  if (ak.length !== ek.length) return false;
  return ek.every((k, i) => ak[i] === k && actualKey[k] === expectedKey[k]);
}

(async () => {
  const uri = process.env.MONGODB_URI;
  if (!uri) {
    console.error('✗ MONGODB_URI is not set — refusing to guess a target database.');
    process.exit(1);
  }
  await mongoose.connect(uri);
  const dbNameMatch = uri.match(/\/([^/?]+)(\?|$)/);
  console.log(`Verifying indexes on database: ${dbNameMatch ? dbNameMatch[1] : '(unknown)'}\n`);

  let anyFailed = false;

  for (const Model of MODELS) {
    const name = Model.modelName;
    const expected = EXPECTED[name];
    if (!expected) {
      console.log(`⚠ ${name}: no expectation defined in this script — add one before trusting this model on staging.`);
      anyFailed = true;
      continue;
    }

    // Model.init() resolves only once this model's own index build has
    // actually completed against THIS connection — not merely "scheduled".
    await Model.init();
    const actual = await Model.collection.indexes();

    for (const exp of expected) {
      const found = actual.find((a) => keysMatch(a.key, exp.key));
      if (!found) {
        console.log(`✗ ${name}: MISSING index ${JSON.stringify(exp.key)}`);
        anyFailed = true;
        continue;
      }
      const uniqueOk = !!exp.unique === !!found.unique;
      const sparseOk = !!exp.sparse === !!found.sparse;
      const ttlOk = exp.expireAfterSeconds === undefined || found.expireAfterSeconds === exp.expireAfterSeconds;
      if (uniqueOk && sparseOk && ttlOk) {
        console.log(`✓ ${name}: ${JSON.stringify(exp.key)}${exp.unique ? ' (unique)' : ''}${exp.sparse ? ' (sparse)' : ''}`);
      } else {
        console.log(`✗ ${name}: ${JSON.stringify(exp.key)} exists but wrong shape `
          + `(unique: expected ${!!exp.unique}, got ${!!found.unique}; `
          + `sparse: expected ${!!exp.sparse}, got ${!!found.sparse}`
          + (exp.expireAfterSeconds !== undefined ? `; expireAfterSeconds: expected ${exp.expireAfterSeconds}, got ${found.expireAfterSeconds}` : '')
          + ')');
        anyFailed = true;
      }
    }
  }

  await mongoose.disconnect();
  if (anyFailed) {
    console.log('\nSOME INDEXES ARE MISSING OR WRONG — do not treat this database as staging-ready yet.');
    process.exit(1);
  }
  console.log('\nAll expected indexes are present and correctly shaped.');
})().catch((e) => { console.error('✗', e.message); process.exit(1); });
