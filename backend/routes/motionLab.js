const crypto = require('crypto');
const router = require('express').Router();
const MotionLabAssessment = require('../models/MotionLabAssessment');
const MotionLabCooldown = require('../models/MotionLabCooldown');
const AppSettings = require('../models/AppSettings');
const { authenticate } = require('../middleware/auth');
const { requireFeature } = require('../middleware/entitlements');
const { requireCricketProfileComplete } = require('../middleware/cricketOnboarding');
const { TOOLS, validateResults, isPostureAssessmentComplete } = require('../utils/motionLab');
const { checkEligibility } = require('../utils/motionLabEligibility');

// Bounds the `results` payload so a malformed or hostile client can't push an
// unbounded JSON blob into a document — generous for these small structured
// objects (Posture's label/value/detail array, the largest of the three, is
// a few hundred bytes for a typical assessment).
const MAX_RESULTS_BYTES = 20_000;

router.use(authenticate);
router.use(requireCricketProfileComplete);
// Subscription-tier feature keys already defined for these tools in
// utils/entitlements.js. This covers ONLY plan entitlement — the release
// holdback and the 14-day cooldown are enforced separately below, via the
// same checkEligibility() service the GET /eligibility endpoint uses, so
// every entry point gets the identical answer.
router.use(requireFeature(...TOOLS));

// GET /api/motion-lab/eligibility?tool=posture
router.get('/eligibility', async (req, res) => {
  try {
    const { tool } = req.query;
    if (!tool) {
      return res.status(400).json({ error: 'Missing required "tool" query parameter' });
    }
    if (!TOOLS.includes(tool)) {
      return res.status(400).json({ error: 'Unsupported tool type' });
    }
    const result = await checkEligibility(req.user, tool);
    res.json(result);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// POST /api/motion-lab/assessments
router.post('/assessments', async (req, res) => {
  try {
    // Never trust a client-supplied ownership or id field — discarded, not
    // merely overwritten, matching routes/bodyComposition.js's convention.
    const { athlete: _ignoredAthlete, _id: _ignoredId, ...body } = req.body;
    const { tool, assessedAt, results, idempotencyKey, algorithmVersion, thresholdVersion, captureQuality } = body;

    if (!TOOLS.includes(tool)) {
      return res.status(400).json({ error: 'Unsupported tool type' });
    }

    // assessedAt is stored as submitted (it's the on-device capture time,
    // informational), but it is NEVER used to decide eligibility or the
    // cooldown below — those are always computed from server time, so a
    // client cannot claim an earlier timestamp to bypass either check.
    const parsedDate = assessedAt ? new Date(assessedAt) : null;
    if (!parsedDate || Number.isNaN(parsedDate.getTime())) {
      return res.status(400).json({ error: 'Invalid or missing assessedAt timestamp' });
    }

    if (typeof idempotencyKey !== 'string' || !idempotencyKey.trim() || idempotencyKey.length > 128) {
      return res.status(400).json({ error: 'Invalid or missing idempotencyKey' });
    }
    const key = idempotencyKey.trim();

    const resultsSize = Buffer.byteLength(JSON.stringify(results ?? {}), 'utf8');
    if (resultsSize > MAX_RESULTS_BYTES) {
      return res.status(413).json({ error: 'Assessment payload too large' });
    }

    const { valid, error } = validateResults(tool, results);
    if (!valid) {
      return res.status(400).json({ error });
    }

    // Scientific-accuracy upgrade metadata — optional, informational only,
    // never consulted for eligibility/cooldown/validity decisions. Absent
    // entirely from older app builds, which is exactly what marks an
    // assessment as legacy (see utils/motionLab.js's isLegacyAssessment).
    if (algorithmVersion !== undefined && (typeof algorithmVersion !== 'string' || algorithmVersion.length > 64)) {
      return res.status(400).json({ error: 'Invalid algorithmVersion' });
    }
    if (thresholdVersion !== undefined && (typeof thresholdVersion !== 'string' || thresholdVersion.length > 64)) {
      return res.status(400).json({ error: 'Invalid thresholdVersion' });
    }
    if (captureQuality !== undefined) {
      if (captureQuality === null || typeof captureQuality !== 'object' || Array.isArray(captureQuality)) {
        return res.status(400).json({ error: 'Invalid captureQuality' });
      }
      if (Buffer.byteLength(JSON.stringify(captureQuality), 'utf8') > MAX_RESULTS_BYTES) {
        return res.status(413).json({ error: 'captureQuality payload too large' });
      }
    }

    // ── Idempotency check FIRST ─────────────────────────────────────────
    // An exact retry of an already-accepted assessment must stay idempotent
    // even if it arrives after the cooldown would otherwise block a *new*
    // submission — it isn't a new submission, so it never touches the
    // cooldown gate at all.
    const existing = await MotionLabAssessment.findOne({ athlete: req.user._id, idempotencyKey: key });
    if (existing) {
      const samePayload =
        existing.tool === tool &&
        existing.assessedAt.getTime() === parsedDate.getTime() &&
        JSON.stringify(existing.results) === JSON.stringify(results);
      if (samePayload) {
        return res.status(200).json(existing);
      }
      return res.status(409).json({
        error: 'This idempotency key was already used for a different assessment',
      });
    }

    // ── Eligibility (release holdback, subscription) ───────────────────
    // Checked before consuming a cooldown slot — an ineligible-for-other-
    // reasons request shouldn't burn the athlete's cooldown window. A
    // COOLDOWN_ACTIVE result here is deliberately NOT rejected at this
    // point: checkEligibility()'s cooldown read is a plain, non-atomic
    // findOne, so the real accept/reject decision for cooldown is left to
    // the atomic findOneAndUpdate below, not to this earlier read.
    const eligibility = await checkEligibility(req.user, tool);
    if (!eligibility.eligible && eligibility.reasonCode !== 'COOLDOWN_ACTIVE') {
      return res.status(403).json({
        error: 'Not eligible for this assessment',
        reasonCode: eligibility.reasonCode,
      });
    }

    // A Posture submission with only ONE view (frontal or sagittal, not
    // both) is saved below either way — never discarded — but must NOT
    // consume the 14-day cooldown: the athlete still needs to come back
    // and capture the missing view, and burning the window on an
    // incomplete attempt would lock them out of ever completing it until
    // the next cycle. Running/Bowling have no such partial-submission
    // concept, so they always consume the gate, same as before.
    const shouldConsumeCooldown = tool !== 'posture' || isPostureAssessmentComplete(results);

    // ── Atomic cooldown gate ─────────────────────────────────────────────
    // A single conditional update on one document, not a find-then-insert
    // sequence: the filter only matches if nextEligibleAt is absent or in
    // the past AT THE MOMENT MongoDB applies the write, so two concurrent
    // requests for the same (athlete, tool) can never both succeed — one
    // wins the match, the other sees the now-updated document and fails to
    // match. No transaction is needed because the guarantee only has to
    // hold for this single document.
    const now = new Date();
    const settings = await AppSettings.motionLab();
    const cooldownMs = settings.motionLabCooldownDays * 24 * 60 * 60 * 1000;
    const nextEligible = new Date(now.getTime() + cooldownMs);
    // Identifies THIS request's advance, so a later rollback can confirm
    // it's still reverting its own write before touching the document — see
    // the schema comment on MotionLabCooldown.lockToken for why that matters.
    const myToken = crypto.randomUUID();

    let previousGate;
    let gateConsumed = false;
    if (shouldConsumeCooldown) {
      // No `upsert` here on purpose — a filter can only ever match a document
      // that already exists, so this branch alone can't tell "never used
      // before" apart from "still in cooldown". That distinction is made
      // explicitly just below.
      try {
        previousGate = await MotionLabCooldown.findOneAndUpdate(
          { athlete: req.user._id, tool, nextEligibleAt: { $lte: now } },
          { $set: { nextEligibleAt: nextEligible, updatedAt: now, lockToken: myToken } },
          { new: false },
        );
      } catch (err) {
        return res.status(500).json({ error: 'Could not evaluate cooldown state' });
      }

      if (!previousGate) {
        // No existing gate document matched the "eligible now" condition.
        // Either this athlete has never used this tool before (no document at
        // all — first use, always allowed, so create the gate now) or an
        // existing one is still in its cooldown window (reject).
        const current = await MotionLabCooldown.findOne({ athlete: req.user._id, tool });
        if (current) {
          return res.status(403).json({
            error: 'This tool is on cooldown',
            reasonCode: 'COOLDOWN_ACTIVE',
            nextAvailableAt: current.nextEligibleAt,
          });
        }
        // First-ever use for this (athlete, tool): create the gate
        // atomically via its unique index — if two first-ever requests race,
        // only one insert wins; the other gets a duplicate-key error here and
        // is correctly told to retry, which will then see the real state.
        try {
          await MotionLabCooldown.create({ athlete: req.user._id, tool, nextEligibleAt: nextEligible, updatedAt: now, lockToken: myToken });
        } catch (err) {
          if (err.code === 11000) {
            return res.status(409).json({
              error: 'This tool was just used from another device — please retry',
              reasonCode: 'COOLDOWN_RACE',
            });
          }
          throw err;
        }
      }
      gateConsumed = true;
    } else {
      // Incomplete posture submission: still respects an EXISTING active
      // cooldown (started by a prior COMPLETE assessment) — rejected the
      // same way, so an athlete can't use a one-view submission to sneak
      // past a cooldown they're already in — but never creates or advances
      // a gate itself. A plain read is enough here: nothing is mutated, so
      // there's no race to serialize against (unlike the branch above,
      // where two concurrent COMPLETE submissions really could both try to
      // consume/create the same gate).
      const current = await MotionLabCooldown.findOne({ athlete: req.user._id, tool });
      if (current && current.nextEligibleAt > now) {
        return res.status(403).json({
          error: 'This tool is on cooldown',
          reasonCode: 'COOLDOWN_ACTIVE',
          nextAvailableAt: current.nextEligibleAt,
        });
      }
    }

    try {
      const doc = await MotionLabAssessment.create({
        athlete: req.user._id,
        tool,
        assessedAt: parsedDate,
        results,
        idempotencyKey: key,
        ...(algorithmVersion !== undefined ? { algorithmVersion } : {}),
        ...(thresholdVersion !== undefined ? { thresholdVersion } : {}),
        ...(captureQuality !== undefined ? { captureQuality } : {}),
      });
      return res.status(201).json(doc);
    } catch (err) {
      // The assessment failed to save after the cooldown gate was already
      // consumed — put the gate back so the athlete doesn't lose this
      // attempt to an unrelated server error. Conditioned on lockToken: if
      // the gate no longer shows the token THIS request set, some other
      // request has already legitimately moved it on (or removed it), and
      // the rollback must not touch it — see the schema comment for why a
      // blind, unconditional rollback is unsafe even without two literally
      // concurrent HTTP requests. Nothing to roll back at all when this
      // submission never touched the gate (an incomplete Posture view).
      if (gateConsumed) {
        if (previousGate) {
          await MotionLabCooldown.updateOne(
            { athlete: req.user._id, tool, lockToken: myToken },
            { $set: { nextEligibleAt: previousGate.nextEligibleAt, lockToken: previousGate.lockToken ?? null } },
          ).catch(() => {}); // best-effort; the original error is what we report
        } else {
          await MotionLabCooldown.deleteOne({ athlete: req.user._id, tool, lockToken: myToken }).catch(() => {});
        }
      }
      if (err.code === 11000) {
        // A genuine race on the same idempotency key slipped past the
        // earlier check (two devices submitting the identical retry at
        // nearly the same instant) — resolve it the same way.
        const raced = await MotionLabAssessment.findOne({ athlete: req.user._id, idempotencyKey: key });
        if (raced) return res.status(200).json(raced);
      }
      throw err;
    }
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

// GET /api/motion-lab/assessments
router.get('/assessments', async (req, res) => {
  try {
    const { tool, limit = 50, skip = 0 } = req.query;
    if (tool !== undefined && !TOOLS.includes(tool)) {
      return res.status(400).json({ error: 'Unsupported tool filter' });
    }
    const limitNum = Math.min(Math.max(Number(limit) || 50, 1), 200);
    const skipNum = Math.max(Number(skip) || 0, 0);

    const query = { athlete: req.user._id };
    if (tool) query.tool = tool;

    const assessments = await MotionLabAssessment.find(query)
      .sort({ assessedAt: -1 })
      .skip(skipNum)
      .limit(limitNum)
      .select('-__v');

    res.json(assessments);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
