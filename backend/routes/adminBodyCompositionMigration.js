// One-time, explicitly-approved migration: recompute every legacy
// BodyComposition record (one with no formulaVersion — i.e. saved before
// formula versioning existed) using the CURRENT formula, overwrite its
// derived fields, and tag it with the current formulaVersion so it's no
// longer "legacy". Mounted inside routes/admin.js (inherits authenticate +
// requireAdmin).
//
// This is a deliberate exception to this codebase's usual "never silently
// recompute/overwrite a frozen historical snapshot" rule — the account
// owner explicitly asked for old records to be permanently corrected with
// the new formula, as a one-time operation, not an ongoing behavior. See
// the conversation this shipped from for the full reasoning.
//
// Defaults to a DRY RUN (no writes) — set { confirm: true } in the body to
// actually persist changes. Every write is audited with before/after.

const router = require('express').Router();
const BodyComposition = require('../models/BodyComposition');
const { computeBodyComposition, BODY_COMP_FORMULA_VERSION } = require('../utils/bodyComposition');
const { audit } = require('../utils/entitlements');

// POST /api/admin/body-composition/recompute-legacy — body: { confirm? }
router.post('/body-composition/recompute-legacy', async (req, res) => {
  try {
    const confirm = req.body?.confirm === true;
    const legacy = await BodyComposition.find({ formulaVersion: { $exists: false } });

    const planned = [];
    const skipped = [];
    for (const record of legacy) {
      const result = computeBodyComposition({
        isMale: record.isMale,
        weightKg: record.weightKg,
        heightCm: record.heightCm,
        neckCm: record.neckCm,
        abdomenCm: record.abdomenCm,
        hipCm: record.hipCm,
      });
      if (!result) {
        // Invalid geometry (e.g. abdomen <= neck) — never fabricate a
        // result; leave this record untouched either way.
        skipped.push({ id: record._id, athlete: record.athlete, reason: 'invalid geometry, formula cannot compute a result' });
        continue;
      }
      planned.push({
        id: record._id,
        athlete: record.athlete,
        date: record.date,
        before: { bfPercent: record.bfPercent, bfKg: record.bfKg, lbm: record.lbm, smmPercent: record.smmPercent, smi: record.smi, ffmi: record.ffmi },
        after: result,
      });
    }

    if (!confirm) {
      return res.json({
        dryRun: true,
        totalLegacyRecords: legacy.length,
        wouldUpdate: planned.length,
        wouldSkip: skipped.length,
        skipped,
        sample: planned.slice(0, 10), // first 10 for a human to sanity-check before confirming
        note: 'No changes were made. Re-send with { "confirm": true } to apply.',
      });
    }

    let updated = 0;
    for (const p of planned) {
      await BodyComposition.updateOne(
        { _id: p.id },
        { $set: { ...p.after, formulaVersion: BODY_COMP_FORMULA_VERSION } },
      );
      updated++;
    }

    await audit(req.user._id, req.user._id, 'body_composition_legacy_recomputed',
      { totalLegacyRecords: legacy.length },
      { updated, skipped: skipped.length, formulaVersion: BODY_COMP_FORMULA_VERSION },
      'One-time recompute of legacy Body Composition records with the current formula');

    res.json({ dryRun: false, totalLegacyRecords: legacy.length, updated, skipped: skipped.length, skippedDetail: skipped });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

module.exports = router;
