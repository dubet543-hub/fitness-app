// Tournament Preparation Calendar — weeksForPreparation/protocol formula and
// the two training-type lookup tables (Days Format / T20 Format), copied
// verbatim from the source Google Sheet. Exact mirror of
// lib/services/preparation_calendar.dart — this is the server's
// authoritative copy, used to compute the frozen snapshot stored with each
// saved history record (see routes/preparationCalendar.js), so a modified
// or buggy client can never persist a mismatched result, and a later
// formula/table change can never alter what an already-saved record shows.

const FORMATS = ['days', 't20'];

const MS_PER_DAY = 86400000;

/** @returns {number} weeksForPreparation, kept at full precision (not rounded) */
function weeksForPreparation(currentDate, startDate) {
  const days = (new Date(startDate).getTime() - new Date(currentDate).getTime()) / MS_PER_DAY;
  return (days / 7) - 1;
}

/** @returns {string} the protocol name for a given weeksForPreparation value */
function protocolFor(weeks) {
  if (weeks < 0.1) return 'Tapering & Priming Protocol';
  if (weeks < 3.1) return 'Pre Competition Phase';
  return 'Standard Periodization (GPP + SPP)';
}

// Each row: week (1-12, or null for the fixed Competition/Post-Comp rows,
// which appear in a fixed order after the numbered weeks), phase, volume
// (the format's own volume column(s), pre-formatted as display text so the
// snapshot is self-contained), gymIntensity, focus.
const DAYS_TABLE = [
  { week: 1, phase: 'GPP (Base Accumulation)', volume: '12–14 Overs', gymIntensity: '65–70%', focus: 'Anatomical adaptation, trunk rotation stability, aerobic base (extensive intervals).' },
  { week: 2, phase: 'GPP (Volume Build)', volume: '16 Overs', gymIntensity: '70%', focus: 'Eccentric lower-body capacity, rear-foot landing mechanics, extensive plyometrics.' },
  { week: 3, phase: 'GPP (Volume Peak)', volume: '18–20 Overs', gymIntensity: '72.5%', focus: 'Hypertrophy, tissue tolerance, repeat-sprint ability.' },
  { week: 4, phase: 'GPP (Planned Deload)', volume: '12 Overs', gymIntensity: '60–65%', focus: 'Unload microcycle: Cut overs by ~35–40%. Tissue recovery, mobility, deload spine.' },
  { week: 5, phase: 'GPP (Re-accumulation)', volume: '20–22 Overs', gymIntensity: '75%', focus: 'Tendon stiffness, eccentric hamstring/quad strength, med-ball rotary power.' },
  { week: 6, phase: 'GPP (Consolidation)', volume: '24 Overs', gymIntensity: '77.5%', focus: 'Finalize structural prep; transition to higher movement velocities.' },
  { week: 7, phase: 'SPP (Max Strength)', volume: '26 Overs', gymIntensity: '82.5–85%', focus: 'Maximal force production (compound lifts: trap bar deadlifts, squats; 3–5 reps).' },
  { week: 8, phase: 'SPP (Strength Overload)', volume: '30 Overs', gymIntensity: '85%', focus: 'Maximal strength; introduce contrast potentiation (heavy pull + broad jump).' },
  { week: 9, phase: 'SPP (Strength Deload)', volume: '20 Overs', gymIntensity: '70%', focus: 'Unload microcycle: Drop bowling volume ~30%. Preserve neural drive, clear fatigue.' },
  { week: 10, phase: 'Pre-Comp (Speed-Strength)', volume: '34–36 Overs', gymIntensity: '75–80% (Velocity)', focus: 'Convert strength to velocity; max run-up intensity; open-wicket match simulations.' },
  { week: 11, phase: 'Pre-Comp (Peak Workload)', volume: '38 Overs', gymIntensity: '65–75% (Dynamic)', focus: 'Peak acute bowling volume; high-intensity spells mimicking multi-day scenarios.' },
  { week: 12, phase: 'Pre-Comp (Taper & Priming)', volume: '24–26 Overs', gymIntensity: '80% (Microdose)', focus: 'Taper week: Drop volume by ~30–35% while keeping bowling intensity at 100% match pace.' },
  { week: null, phase: 'Competition (In-Season)', volume: 'Cap: 24–30 Overs', gymIntensity: '80–85% (Low Reps)', focus: 'Match play; microdosed neural priming (1–2 sets of 2–3 explosive reps); active recovery.' },
  { week: null, phase: 'Competition (In-Season)', volume: 'Cap: 24–30 Overs', gymIntensity: '80–85% (Low Reps)', focus: 'Match play; monitor bowling spike days; thoracic and hip mobility maintenance.' },
  { week: null, phase: 'Post-Comp (Active Flush)', volume: 'Rest / Light Net Drill', gymIntensity: '50–60%', focus: 'Regenerative aerobic flush, soft-tissue restoration, joint decompression.' },
  { week: null, phase: 'Post-Comp (Rehab & Reset)', volume: '0 Overs (Rest)', gymIntensity: 'Unloaded / Bodyweight', focus: 'Musculoskeletal screening, addressing bilateral imbalances, deloading shoulder/spine.' },
];

const T20_TABLE = [
  { week: 1, phase: 'GPP (Accumulation)', volume: '36 balls · 6 Overs', gymIntensity: '65% 1RM', focus: 'Anatomical adaptation, eccentric rear-foot landing tolerance, Zone 2 aerobic base.' },
  { week: 2, phase: 'GPP (Build)', volume: '48 balls · 8 Overs', gymIntensity: '67.5% 1RM', focus: 'Unilateral lower-body hypertrophy, anti-rotation core endurance, extensive pogo hops.' },
  { week: 3, phase: 'GPP (Volume Peak)', volume: '60 balls · 10 Overs', gymIntensity: '70% 1RM', focus: 'Tissue tolerance, repeat-sprint ability, shoulder/scapular stabiliser volume.' },
  { week: 4, phase: 'GPP (Planned Deload)', volume: '42 balls · 7 Overs', gymIntensity: '60% 1RM', focus: 'Volume cut ~30%: Spinal decompression, hip/thoracic mobility, technical check.' },
  { week: 5, phase: 'SPP (Force Accumulation)', volume: '66 balls · 11 Overs', gymIntensity: '77.5–80% 1RM', focus: 'Shift to maximal strength (bilateral hinges/squats), med-ball rotational power.' },
  { week: 6, phase: 'SPP (Strength Build)', volume: '78 balls · 13 Overs', gymIntensity: '82.5% 1RM', focus: 'Front-foot plant eccentric braking (heavy split squats/isometrics), sprint acceleration.' },
  { week: 7, phase: 'SPP (Peak Force)', volume: '90 balls · 15 Overs', gymIntensity: '85% 1RM', focus: 'Peak maximal strength (3–5 rep sets); delivery stride approach velocity.' },
  { week: 8, phase: 'SPP (Consolidation Deload)', volume: '60 balls · 10 Overs', gymIntensity: '70% 1RM', focus: 'Brief mid-SPP reload: Prevents lumbar bone stress; short explosive contrast sets.' },
  { week: 9, phase: 'Pre-Comp (Specific Overload)', volume: '108 balls · 18 Overs', gymIntensity: '55–65% 1RM / PAP', focus: 'Peak chronic bowling volume; spell density (3 × 2-over spells at 100% match intent).' },
  { week: 10, phase: 'Pre-Comp (Match Simulation)', volume: '96 balls · 16 Overs', gymIntensity: '50–60% (High Velocity)', focus: 'Match scenarios (Death overs, powerplay field restrictions); bar speed > 1.0 m/s.' },
  { week: 11, phase: 'Pre-Comp (Taper Phase 1)', volume: '72 balls · 12 Overs', gymIntensity: '75% 1RM (Low Reps)', focus: 'Volume drops ~25%: High intensity, full run-up velocity, minimal fatigue carryover.' },
  { week: 12, phase: 'Pre-Comp (Taper & Prime)', volume: '54 balls · 9 Overs', gymIntensity: '80% (Neural Primer)', focus: 'Sharp taper: 2 micro-spells; low volume, max speed; CNS primed for competition.' },
  { week: null, phase: 'Competition (Matches)', volume: '72–96 balls · 12–16 Overs', gymIntensity: '80–85% (Microdose)', focus: 'Match execution; 1–2 gym maintenance sets (2–3 reps); post-match recovery.' },
  { week: null, phase: 'Competition (Matches)', volume: '72–96 balls · 12–16 Overs', gymIntensity: '80–85% (Microdose)', focus: 'Tournament performance; soft-tissue flushes; monitoring daily shoulder IR/ER ROM.' },
  { week: null, phase: 'Post-Comp (Active Flush)', volume: '0 balls · 0 Overs', gymIntensity: '50% 1RM (Off-Feet)', focus: 'Active recovery, hydrotherapy, cycling flushes, zero spinal impact.' },
  { week: null, phase: 'Post-Comp (Screen & Reset)', volume: '0 balls · 0 Overs', gymIntensity: 'Unloaded / Mobility', focus: 'Musculoskeletal screening, hip/lumbar assessment, baseline preparation for next cycle.' },
];

const TABLES = { days: DAYS_TABLE, t20: T20_TABLE };

function tableFor(format) {
  const table = TABLES[format];
  if (!table) throw new Error(`Unknown Preparation Calendar format: ${format}`);
  return table;
}

/** The fixed Competition + Post-Competition reference rows (week === null), in table order. */
function competitionRows(format) {
  return tableFor(format).filter((r) => r.week === null);
}

/** The single numbered row for `week` (1-12), or null if out of range. */
function rowForWeek(format, week) {
  return tableFor(format).find((r) => r.week === week) ?? null;
}

module.exports = {
  FORMATS, DAYS_TABLE, T20_TABLE,
  weeksForPreparation, protocolFor, tableFor, competitionRows, rowForWeek,
};
