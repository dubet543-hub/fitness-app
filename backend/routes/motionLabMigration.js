// Trusted, admin-only Motion Lab migration endpoint — Step 19C.8.
//
// Deliberately separate from routes/motionLab.js's athlete-facing
// POST /assessments: that endpoint always anchors the cooldown gate to the
// SERVER's "now" at submission time, which is correct for a live
// assessment (its assessedAt always equals "now") but wrong for a
// backfilled historical one — it would incorrectly push the athlete's
// cooldown out to "today + 14 days" instead of reflecting their real,
// possibly-already-expired, historical window. Trusting a client-supplied
// assessedAt for cooldown math on the GENERAL athlete-facing endpoint would
// reopen exactly the timestamp-manipulation bypass that endpoint's design
// deliberately avoids (see its own comments). This endpoint is safe to
// trust assessedAt specifically BECAUSE it requires admin authorisation —
// an athlete cannot reach it at all — not because the validation here is
// any looser.
//
// Mounted inside routes/admin.js (inherits authenticate + requireAdmin),
// and only when ENABLE_MOTION_LAB_MIGRATION=true (see server.js) — off by
// default, independent of ENABLE_MOTION_LAB_API.

const mongoose = require('mongoose');
const router = require('express').Router();
const MotionLabAssessment = require('../models/MotionLabAssessment');
const MotionLabCooldown = require('../models/MotionLabCooldown');
const MotionLabMigrationAudit = require('../models/MotionLabMigrationAudit');
const AppSettings = require('../models/AppSettings');
const User = require('../models/User');
const { TOOLS, validateResults, normalizeLegacyPostureResults } = require('../utils/motionLab');

const MAX_BATCH_SIZE = 50;
const MAX_RESULTS_BYTES = 20_000;
// A record claiming to be older than this is far more likely to be
// malformed/garbage than a genuine historical assessment — reject rather
// than silently accept an absurd date. Generous on purpose: this is a
// sanity bound, not a product rule.
const MAX_HISTORICAL_AGE_MS = 5 * 365 * 24 * 60 * 60 * 1000; // 5 years

// POST /api/admin/motion-lab/migrate
// Body: { athleteId, records: [{ tool, assessedAt, results, idempotencyKey }] }
//
// Every record is processed independently and reported independently — one
// invalid record in a batch never aborts the others. Ownership is always
// the explicit, admin-supplied athleteId (verified to be a real user id),
// never inferred from any request header or token subject other than the
// admin's own (who is making the call, not who the data belongs to).
router.post('/migrate', async (req, res) => {
  try {
    const { athleteId, records } = req.body;
    if (typeof athleteId !== 'string' || !athleteId.trim()) {
      return res.status(400).json({ error: 'athleteId is required' });
    }
    const athlete = await User.findById(athleteId).select('_id');
    if (!athlete) {
      return res.status(404).json({ error: 'Athlete not found' });
    }
    if (!Array.isArray(records) || records.length === 0) {
      return res.status(400).json({ error: 'records must be a non-empty array' });
    }
    if (records.length > MAX_BATCH_SIZE) {
      return res.status(400).json({ error: `Batch too large — max ${MAX_BATCH_SIZE} records per request` });
    }

    const settings = await AppSettings.motionLab();
    const cooldownMs = settings.motionLabCooldownDays * 24 * 60 * 60 * 1000;
    const now = new Date();

    const results = [];
    for (const record of records) {
      results.push(await migrateOne({
        adminId: req.user._id, athleteId: athlete._id, record, cooldownMs, now,
      }));
    }
    res.json({ results });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

async function migrateOne({ adminId, athleteId, record, cooldownMs, now }) {
  const { tool, assessedAt: assessedAtRaw, results: rawResults, idempotencyKey } = record || {};
  // A legacy on-device posture record (from before frontal+sagittal became
  // one assessment) arrives as the old { mode, results } shape — a real
  // captured view, not fabricated data. Normalized to the current shape
  // ONCE here, at the migration boundary, so every stored
  // MotionLabAssessment document — live or migrated — has exactly one
  // shape downstream; a payload already in the current shape (or any
  // non-posture tool) passes through unchanged.
  const results = (tool === 'posture' && normalizeLegacyPostureResults(rawResults)) || rawResults;
  const audit = {
    admin: adminId, athlete: athleteId, tool, idempotencyKey,
    assessedAt: undefined, outcome: '', reason: '', cooldownGateSetTo: undefined,
  };

  if (!TOOLS.includes(tool)) {
    return logAndReturn(audit, 'rejected', 'Unsupported tool');
  }
  const assessedAt = assessedAtRaw ? new Date(assessedAtRaw) : null;
  if (!assessedAt || Number.isNaN(assessedAt.getTime())) {
    return logAndReturn(audit, 'rejected', 'Invalid or missing assessedAt');
  }
  if (assessedAt.getTime() > now.getTime()) {
    return logAndReturn(audit, 'rejected', 'assessedAt is in the future — this is a migration of history, not a live submission');
  }
  if (now.getTime() - assessedAt.getTime() > MAX_HISTORICAL_AGE_MS) {
    return logAndReturn(audit, 'rejected', 'assessedAt is implausibly far in the past');
  }
  if (typeof idempotencyKey !== 'string' || !idempotencyKey.trim() || idempotencyKey.length > 128) {
    return logAndReturn(audit, 'rejected', 'Invalid or missing idempotencyKey');
  }
  const key = idempotencyKey.trim();
  audit.assessedAt = assessedAt;

  const resultsSize = Buffer.byteLength(JSON.stringify(results ?? {}), 'utf8');
  if (resultsSize > MAX_RESULTS_BYTES) {
    return logAndReturn(audit, 'rejected', 'Results payload too large');
  }
  const { valid, error } = validateResults(tool, results);
  if (!valid) return logAndReturn(audit, 'rejected', error);

  // Idempotency first, exactly like the live endpoint: an exact retry of
  // an already-migrated record is a no-op success; a conflicting reuse of
  // the same key is rejected. Neither touches the cooldown gate.
  const existing = await MotionLabAssessment.findOne({ athlete: athleteId, idempotencyKey: key });
  if (existing) {
    const samePayload = existing.tool === tool &&
      existing.assessedAt.getTime() === assessedAt.getTime() &&
      JSON.stringify(existing.results) === JSON.stringify(results);
    return logAndReturn(
      audit,
      samePayload ? 'duplicate' : 'conflict',
      samePayload ? 'Exact retry of an already-migrated record' : 'This key was already migrated with a different payload',
    );
  }

  // Cooldown reconciliation — ratchet the gate forward to at least
  // assessedAt + cooldownDays, NEVER backward. $max is still the right
  // primitive for THAT part: it can only raise the stored value, never
  // lower it, so it can never undo a legitimate newer live submission's
  // own (necessarily later) gate, and is safe under any interleaving with
  // a concurrent live request for the same athlete+tool — whichever write
  // lands second simply recomputes against whatever is actually there,
  // same as MongoDB's own single-document atomicity guarantees everywhere
  // else in this codebase (see MotionLabCooldown's own comment).
  //
  // Step 19C.11: the gate update and the assessment write are now wrapped
  // in one multi-document transaction, not left as two independent
  // writes. The original design (a prior version of this file) left the
  // $max update in place even if the assessment write failed afterward,
  // reasoning that "the historical fact remains true regardless of
  // whether saving the content succeeded." That is true in the abstract,
  // but it has a real, concrete failure mode: a first-ever migrated
  // record whose assessment write fails leaves the athlete with a cooldown
  // gate in the future and ZERO visible assessment record explaining why —
  // genuinely "incorrectly locked out" from their own point of view, with
  // no record of ever having used the tool. A transaction removes the
  // question entirely: either both writes land together, or neither does.
  // This endpoint is low-volume and admin-only, so the extra cost of a
  // real transaction here is irrelevant — unlike routes/motionLab.js's
  // live endpoint, which deliberately uses single-document atomicity
  // instead of a transaction for its own, very different (high-volume,
  // athlete-facing) performance profile. That endpoint is untouched.
  const target = new Date(assessedAt.getTime() + cooldownMs);
  const session = await mongoose.startSession();
  let gate;
  try {
    await session.withTransaction(async () => {
      gate = await MotionLabCooldown.findOneAndUpdate(
        { athlete: athleteId, tool },
        { $max: { nextEligibleAt: target }, $set: { updatedAt: now } },
        { upsert: true, new: true, session },
      );
      await MotionLabAssessment.create(
        [{ athlete: athleteId, tool, assessedAt, results, idempotencyKey: key, source: 'migration' }],
        { session },
      );
    });
  } catch (err) {
    if (err.code === 11000) {
      // Lost a race to a concurrent migration attempt for the identical
      // record. The transaction aborted, so THIS attempt's gate update was
      // rolled back cleanly — the other, successful attempt's own
      // transaction is what actually holds the gate now.
      const raced = await MotionLabAssessment.findOne({ athlete: athleteId, idempotencyKey: key });
      return logAndReturn(audit, raced ? 'duplicate' : 'rejected', 'Lost a race to a concurrent migration of the same record');
    }
    // The transaction aborted for any other reason — MongoDB itself rolled
    // back BOTH the cooldown advance and the never-committed assessment
    // write. There is nothing left to manually undo, and no window where
    // the gate reflects a record that doesn't exist. Recovery procedure:
    // retrying this exact record (same idempotencyKey) later is always
    // safe — nothing was left in a partial state to clean up first.
    return logAndReturn(audit, 'rejected', `Migration failed, fully rolled back: ${err.message}`);
  } finally {
    await session.endSession();
  }

  audit.cooldownGateSetTo = gate.nextEligibleAt;
  return logAndReturn(audit, 'created', '');
}

async function logAndReturn(audit, outcome, reason) {
  audit.outcome = outcome;
  audit.reason = reason;
  await MotionLabMigrationAudit.create(audit).catch(() => {});
  return {
    idempotencyKey: audit.idempotencyKey,
    tool: audit.tool,
    outcome,
    reason,
    cooldownGateSetTo: audit.cooldownGateSetTo,
  };
}

module.exports = router;
