// Body-composition compute + grading — ported verbatim from the mobile app
// (lib/screens/body_composition_screen.dart) so the admin shows the SAME result
// the athlete sees. Everything is derived from the stored input measurements.

const log10 = (x) => Math.log(x) / Math.log(10);

// Mirrors lib/screens/body_composition_screen.dart's kBodyCompFormulaVersion
// exactly — must stay in lockstep with the mobile constant. Tag any NEW
// admin-entered record with this so it isn't perpetually shown as "Legacy".
export const BODY_COMP_FORMULA_VERSION = 'navy-2026-09';

export function computeBCA({ isMale, weightKg, heightCm, neckCm, abdomenCm, hipCm }) {
  if (!weightKg || !heightCm || !neckCm || !abdomenCm) return null;

  let bfPct;
  if (isMale) {
    // BF% = 86.010 × log10(abdomen-neck) − 70.041 × log10(height) + 30.30
    const diff = abdomenCm - neckCm;
    if (diff <= 0) return null;
    bfPct = 86.010 * log10(diff) - 70.041 * log10(heightCm) + 30.30;
  } else {
    if (!hipCm || hipCm <= 0) return null;
    const sum = abdomenCm + hipCm - neckCm;
    if (sum <= 0) return null;
    // BF% = 163.305 × log10(abdomen+hip-neck) − 97.684 × log10(height) − 104.912
    bfPct = 163.305 * log10(sum) - 97.684 * log10(heightCm) - 104.912;
  }
  bfPct = Math.min(50, Math.max(2, bfPct));

  const bfKg = (weightKg * bfPct) / 100;
  const lbm  = weightKg - bfKg;

  const bmc             = lbm * 0.065;
  const lst             = lbm * 0.935;
  const tsm             = lst * 0.5829;
  const essentialOrgans = lst * 0.1230;
  const skinConnective  = lst * 0.1123;
  const nonMuscleFluid  = lst * 0.1818;
  const asm             = tsm * 0.75;
  const axial           = tsm * 0.25;

  const hm = heightCm / 100;

  return {
    isMale, weightKg, heightCm, neckCm, abdomenCm, hipCm,
    bfPercent: bfPct, bfKg, lbm, bmc, lst, tsm,
    essentialOrgans, skinConnective, nonMuscleFluid, asm, axial,
    smmPercent: (tsm / weightKg) * 100,
    smi: tsm / (hm * hm),
    relativeAsm: (asm / weightKg) * 100,
    mbr: lbm / bmc,
    ffmi: lbm / (hm * hm),
    appendicularToTotal: (asm / weightKg) * 100,
    axialToTotal: (axial / weightKg) * 100,
  };
}

// True when a stored record carries its own frozen primary results — the
// server only ever stores bfPercent/bfKg/lbm/smmPercent/smi/ffmi (what the
// mobile app's sync payload sends), never the full LBM-breakdown. A record
// with these is NEVER recomputed from raw circumference inputs, regardless
// of whether formulaVersion is also present.
export function hasStoredResult(rec) {
  return rec != null
    && typeof rec.bfPercent === 'number'
    && typeof rec.bfKg === 'number'
    && typeof rec.lbm === 'number'
    && typeof rec.weightKg === 'number'
    && typeof rec.heightCm === 'number';
}

// Reconstructs the full analysis from a record's STORED primary results
// (bfPercent/bfKg/lbm/smmPercent/smi/ffmi) — never re-derives bfPercent/bfKg
// /lbm themselves from raw inputs, so this is immune to the log-formula's
// constants changing later. The secondary LBM-breakdown fields (bmc/lst/tsm/
// organs/etc.) aren't stored server-side at all, so they're derived here
// from the STORED lbm using the same fixed ratio constants computeBCA uses
// (0.065/0.935/0.5829/0.75/0.25/...) — those ratios are not part of the
// versioned bf%-log-formula (see kBodyCompFormulaVersion's own comment in
// lib/screens/body_composition_screen.dart), so deriving from a frozen lbm
// reproduces exactly what a true full snapshot would have stored.
export function fromStoredResult(rec) {
  const { isMale, weightKg, heightCm, bfPercent, bfKg, lbm, smmPercent, smi, ffmi } = rec;
  const bmc             = lbm * 0.065;
  const lst             = lbm * 0.935;
  const tsm             = lst * 0.5829;
  const essentialOrgans = lst * 0.1230;
  const skinConnective  = lst * 0.1123;
  const nonMuscleFluid  = lst * 0.1818;
  const asm             = tsm * 0.75;
  const axial           = tsm * 0.25;
  return {
    isMale, weightKg, heightCm,
    neckCm: rec.neckCm, abdomenCm: rec.abdomenCm, hipCm: rec.hipCm,
    bfPercent, bfKg, lbm, bmc, lst, tsm,
    essentialOrgans, skinConnective, nonMuscleFluid, asm, axial,
    smmPercent: typeof smmPercent === 'number' ? smmPercent : (tsm / weightKg) * 100,
    smi: typeof smi === 'number' ? smi : tsm / ((heightCm / 100) ** 2),
    relativeAsm: (asm / weightKg) * 100,
    mbr: lbm / bmc,
    ffmi: typeof ffmi === 'number' ? ffmi : lbm / ((heightCm / 100) ** 2),
    appendicularToTotal: (asm / weightKg) * 100,
    axialToTotal: (axial / weightKg) * 100,
  };
}

// The one entry point admin UI should call to read back a record's result.
// Prefers the frozen stored snapshot always; only falls back to a genuine
// live recompute (from raw circumference inputs, via the formula that is
// CURRENTLY in this bundle) for a record that truly lacks stored primary
// results — e.g. a very old entry predating server-side bfPercent storage.
// [isLegacyEstimate] distinguishes "frozen but unversioned" (bfPercent is
// real, just no formulaVersion tag) from "genuinely recomputed just now"
// (no stored result existed at all) — both get a legacy label in the UI,
// worded differently per lib/screens/body_composition_screen.dart's
// isLegacyEstimate convention.
export function readResult(rec) {
  if (hasStoredResult(rec)) {
    return { result: fromStoredResult(rec), isLegacyEstimate: false, hasVersion: typeof rec.formulaVersion === 'string' && rec.formulaVersion.length > 0 };
  }
  return { result: computeBCA(rec), isLegacyEstimate: true, hasVersion: false };
}

// ── Grades (label + color) — mirror the mobile grading functions ──────────────

const RED = '#EF4444', GREEN = '#00CF74', BLUE = '#4AADFF', AMBER = '#F59E0B', PURPLE = '#9D8AFF';
const G = (label, color) => ({ label, color });

export function gradeBF(pct, male) {
  if (male) {
    if (pct < 5)   return G('Below Essential', RED);
    if (pct <= 13) return G('Elite / Athletic', GREEN);
    if (pct <= 17) return G('Good / Competitive', BLUE);
    if (pct <= 24) return G('Moderate / Transition', AMBER);
    return G('High', RED);
  }
  if (pct < 12)  return G('Below Essential', RED);
  if (pct <= 20) return G('Elite / Athletic', GREEN);
  if (pct <= 24) return G('Good / Competitive', BLUE);
  if (pct <= 31) return G('Moderate / Transition', AMBER);
  return G('High', RED);
}

export function gradeFFMI(v, male) {
  if (male) {
    if (v < 18)  return G('Below Average', RED);
    if (v < 20)  return G('Average / Untrained', AMBER);
    if (v < 22)  return G('Good / Athletic', BLUE);
    if (v < 24)  return G('Advanced / Excellent', GREEN);
    if (v <= 25) return G('Elite Natural Limit', PURPLE);
    return G('Exceptional Outlier', PURPLE);
  }
  if (v < 15)  return G('Below Average', RED);
  if (v < 18)  return G('Good Baseline', AMBER);
  if (v < 20)  return G('Advanced Athletic', BLUE);
  if (v < 22)  return G('Elite / Exceptional', GREEN);
  return G('Exceptional', PURPLE);
}

export function gradeSMM(pct, male) {
  if (male) {
    if (pct < 39) return G('Deficient – Risk Zone', RED);
    if (pct < 43) return G('Sub-Optimal / Lean', AMBER);
    if (pct < 48) return G('Optimal / Athletic', GREEN);
    return G('Elite / Hypertrophic', BLUE);
  }
  if (pct < 32) return G('Deficient – Risk Zone', RED);
  if (pct < 36) return G('Sub-Optimal / Lean', AMBER);
  if (pct < 40) return G('Optimal / Athletic', GREEN);
  return G('Elite / Hypertrophic', BLUE);
}

export function gradeSMI(v, male) {
  if (male) {
    if (v < 8.5)   return G('Deficient – Risk Zone', RED);
    if (v < 9.5)   return G('Sub-Optimal / Lean', AMBER);
    if (v <= 11.5) return G('Optimal / Athletic', GREEN);
    return G('Elite / Hypertrophic', BLUE);
  }
  if (v < 7.0)  return G('Deficient – Risk Zone', RED);
  if (v < 8.0)  return G('Sub-Optimal / Lean', AMBER);
  if (v <= 9.5) return G('Optimal / Athletic', GREEN);
  return G('Elite / Hypertrophic', BLUE);
}

export function gradeRelASM(pct, male) {
  if (male) {
    if (pct < 19.4) return G('Clinical Risk (Sarcopenic)', RED);
    if (pct < 26.0) return G('Low / Under-Conditioned', AMBER);
    if (pct < 31.5) return G('Average / Healthy Baseline', BLUE);
    if (pct < 35.0) return G('Well-Conditioned', GREEN);
    return G('Elite / Highly Conditioned', PURPLE);
  }
  if (pct < 15.0) return G('Clinical Risk (Sarcopenic)', RED);
  if (pct < 21.0) return G('Low / Under-Conditioned', AMBER);
  if (pct < 26.5) return G('Average / Healthy Baseline', BLUE);
  if (pct < 30.0) return G('Well-Conditioned', GREEN);
  return G('Elite / Highly Conditioned', PURPLE);
}

export function gradeMBR(v) {
  if (v < 15) return G('Critical – Under-Muscled', RED);
  if (v < 19) return G('Weak / Sedentary', AMBER);
  if (v < 24) return G('Normal / Healthy Baseline', BLUE);
  return G('Strong / Athletic Framework', GREEN);
}

// Appendicular / axial muscle are fixed shares of total skeletal muscle (75% /
// 25%), so their % of body weight moves in lockstep with SMM %. The cut-offs
// are the SMM % bands scaled by those shares, keeping the grades consistent
// with the Skeletal Muscle % grade instead of pinning everyone at Grade 4.
const SMM_BANDS = { male: [39, 43, 48], female: [32, 36, 40] };
const scaledBands = (male, share) => SMM_BANDS[male ? 'male' : 'female'].map(b => b * share);

export function gradeAppendicular(pct, male) {
  const [risk, compact, balanced] = scaledBands(male, 0.75);
  if (pct < risk)     return G('Grade 4 – At Risk', RED);
  if (pct < compact)  return G('Grade 3 – Compact', AMBER);
  if (pct < balanced) return G('Grade 2 – Balanced', GREEN);
  return G('Grade 1 – Distal Lever Dominant', BLUE);
}

export function gradeAxial(pct, male) {
  const [risk, compact, balanced] = scaledBands(male, 0.25);
  if (pct < risk)     return G('Grade 4 – Structural Insufficiency', RED);
  if (pct < compact)  return G('Grade 3 – Elongated / Locomotive', AMBER);
  if (pct < balanced) return G('Grade 2 – Balanced Core Base', GREEN);
  return G('Grade 1 – Rotational Anchor', BLUE);
}

// ── Interpretation ────────────────────────────────────────────────────────────

export function interpret(r) {
  const male = r.isMale;
  const isAtRisk   = r.bfPercent > (male ? 24 : 31) || r.smmPercent < (male ? 39 : 32);
  const isAthletic = r.bfPercent <= (male ? 13 : 20) && r.smmPercent >= (male ? 43 : 36);
  const overallLabel = isAtRisk ? 'Sub-optimal / At-Risk' : isAthletic ? 'Optimal / Athletic' : 'Balanced / Developing';
  const overallColor = isAtRisk ? RED : isAthletic ? GREEN : AMBER;

  const actions = [];
  if (r.bfPercent > (male ? 17 : 24))
    actions.push('Nutrition: Create a modest caloric deficit (300–500 kcal/day) with high protein intake (≥1.8g/kg) to reduce body fat while preserving lean mass.');
  if (r.smmPercent < (male ? 43 : 36))
    actions.push('Exercise: Prioritise progressive resistance training (3–5 sessions/week) with compound lifts to increase skeletal muscle mass.');
  if (r.relativeAsm < (male ? 31.5 : 26.5))
    actions.push('Focus on limb strengthening — squats, lunges, deadlifts, and upper-body pulls to develop appendicular muscle mass.');
  if (actions.length === 0)
    actions.push('Maintain current training and nutrition protocols. Focus on consistency and progressive overload.');
  actions.push('Follow-up body composition assessment recommended in 8–12 weeks to track adaptations.');

  return { overallLabel, overallColor, actions, limbDominant: r.appendicularToTotal > r.axialToTotal };
}
