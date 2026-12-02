// Body-composition compute — ported verbatim from the mobile app
// (lib/screens/body_composition_screen.dart's _compute()) and kept in
// lockstep with frontend/src/utils/bodyComposition.js's computeBCA(). All
// three must always agree: this is the one place the backend recomputes
// anything, and only for the explicit, user-approved one-time legacy
// migration in routes/adminBodyCompositionMigration.js — never on an
// ordinary read.

const log10 = (x) => Math.log(x) / Math.log(10);

// Mirrors lib/screens/body_composition_screen.dart's kBodyCompFormulaVersion
// and frontend/src/utils/bodyComposition.js's BODY_COMP_FORMULA_VERSION
// exactly. Bump all three together the next time the formula changes.
const BODY_COMP_FORMULA_VERSION = 'navy-2026-09';

/// Returns the 6 fields the BodyComposition schema actually stores
/// (bfPercent/bfKg/lbm/smmPercent/smi/ffmi), or null if the geometry is
/// invalid (abdomen <= neck for men, abdomen+hip <= neck for women) — never
/// fabricates a result for inputs the real formula can't handle.
function computeBodyComposition({ isMale, weightKg, heightCm, neckCm, abdomenCm, hipCm }) {
  if (!weightKg || !heightCm || !neckCm || !abdomenCm) return null;

  let bfPct;
  if (isMale) {
    const diff = abdomenCm - neckCm;
    if (diff <= 0) return null;
    bfPct = 86.010 * log10(diff) - 70.041 * log10(heightCm) + 30.30;
  } else {
    if (!hipCm || hipCm <= 0) return null;
    const sum = abdomenCm + hipCm - neckCm;
    if (sum <= 0) return null;
    bfPct = 163.305 * log10(sum) - 97.684 * log10(heightCm) - 104.912;
  }
  bfPct = Math.min(50, Math.max(2, bfPct));

  const bfKg = (weightKg * bfPct) / 100;
  const lbm = weightKg - bfKg;
  const lst = lbm * 0.935;
  const tsm = lst * 0.5829;
  const hm = heightCm / 100;

  return {
    bfPercent: bfPct,
    bfKg,
    lbm,
    smmPercent: (tsm / weightKg) * 100,
    smi: tsm / (hm * hm),
    ffmi: lbm / (hm * hm),
  };
}

module.exports = { computeBodyComposition, BODY_COMP_FORMULA_VERSION };
