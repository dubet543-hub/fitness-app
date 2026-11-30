// Tournament Preparation Calendar — weeksForPreparation/protocol formula and
// the two training-type lookup tables (Days Format / T20 Format), copied
// verbatim from the source Google Sheet. Exact mirror of
// backend/utils/preparationCalendar.js — pure, unit-testable: no widget, no
// network.

enum PrepFormat { days, t20 }

/// One row of either table. [week] is 1-12 for a numbered training week, or
/// null for one of the 4 fixed Competition/Post-Competition reference rows.
/// [volume] is pre-formatted display text — "12–14 Overs" for Days, or
/// "36 balls · 6 Overs" for T20 (that format's own volume column(s)
/// combined into one string, exactly as shown in the sheet).
class PrepTableRow {
  final int? week;
  final String phase;
  final String volume;
  final String gymIntensity;
  final String focus;
  const PrepTableRow({
    required this.week,
    required this.phase,
    required this.volume,
    required this.gymIntensity,
    required this.focus,
  });
}

const List<PrepTableRow> kDaysFormatTable = [
  PrepTableRow(week: 1, phase: 'GPP (Base Accumulation)', volume: '12–14 Overs', gymIntensity: '65–70%', focus: 'Anatomical adaptation, trunk rotation stability, aerobic base (extensive intervals).'),
  PrepTableRow(week: 2, phase: 'GPP (Volume Build)', volume: '16 Overs', gymIntensity: '70%', focus: 'Eccentric lower-body capacity, rear-foot landing mechanics, extensive plyometrics.'),
  PrepTableRow(week: 3, phase: 'GPP (Volume Peak)', volume: '18–20 Overs', gymIntensity: '72.5%', focus: 'Hypertrophy, tissue tolerance, repeat-sprint ability.'),
  PrepTableRow(week: 4, phase: 'GPP (Planned Deload)', volume: '12 Overs', gymIntensity: '60–65%', focus: 'Unload microcycle: Cut overs by ~35–40%. Tissue recovery, mobility, deload spine.'),
  PrepTableRow(week: 5, phase: 'GPP (Re-accumulation)', volume: '20–22 Overs', gymIntensity: '75%', focus: 'Tendon stiffness, eccentric hamstring/quad strength, med-ball rotary power.'),
  PrepTableRow(week: 6, phase: 'GPP (Consolidation)', volume: '24 Overs', gymIntensity: '77.5%', focus: 'Finalize structural prep; transition to higher movement velocities.'),
  PrepTableRow(week: 7, phase: 'SPP (Max Strength)', volume: '26 Overs', gymIntensity: '82.5–85%', focus: 'Maximal force production (compound lifts: trap bar deadlifts, squats; 3–5 reps).'),
  PrepTableRow(week: 8, phase: 'SPP (Strength Overload)', volume: '30 Overs', gymIntensity: '85%', focus: 'Maximal strength; introduce contrast potentiation (heavy pull + broad jump).'),
  PrepTableRow(week: 9, phase: 'SPP (Strength Deload)', volume: '20 Overs', gymIntensity: '70%', focus: 'Unload microcycle: Drop bowling volume ~30%. Preserve neural drive, clear fatigue.'),
  PrepTableRow(week: 10, phase: 'Pre-Comp (Speed-Strength)', volume: '34–36 Overs', gymIntensity: '75–80% (Velocity)', focus: 'Convert strength to velocity; max run-up intensity; open-wicket match simulations.'),
  PrepTableRow(week: 11, phase: 'Pre-Comp (Peak Workload)', volume: '38 Overs', gymIntensity: '65–75% (Dynamic)', focus: 'Peak acute bowling volume; high-intensity spells mimicking multi-day scenarios.'),
  PrepTableRow(week: 12, phase: 'Pre-Comp (Taper & Priming)', volume: '24–26 Overs', gymIntensity: '80% (Microdose)', focus: 'Taper week: Drop volume by ~30–35% while keeping bowling intensity at 100% match pace.'),
  PrepTableRow(week: null, phase: 'Competition (In-Season)', volume: 'Cap: 24–30 Overs', gymIntensity: '80–85% (Low Reps)', focus: 'Match play; microdosed neural priming (1–2 sets of 2–3 explosive reps); active recovery.'),
  PrepTableRow(week: null, phase: 'Competition (In-Season)', volume: 'Cap: 24–30 Overs', gymIntensity: '80–85% (Low Reps)', focus: 'Match play; monitor bowling spike days; thoracic and hip mobility maintenance.'),
  PrepTableRow(week: null, phase: 'Post-Comp (Active Flush)', volume: 'Rest / Light Net Drill', gymIntensity: '50–60%', focus: 'Regenerative aerobic flush, soft-tissue restoration, joint decompression.'),
  PrepTableRow(week: null, phase: 'Post-Comp (Rehab & Reset)', volume: '0 Overs (Rest)', gymIntensity: 'Unloaded / Bodyweight', focus: 'Musculoskeletal screening, addressing bilateral imbalances, deloading shoulder/spine.'),
];

const List<PrepTableRow> kT20FormatTable = [
  PrepTableRow(week: 1, phase: 'GPP (Accumulation)', volume: '36 balls · 6 Overs', gymIntensity: '65% 1RM', focus: 'Anatomical adaptation, eccentric rear-foot landing tolerance, Zone 2 aerobic base.'),
  PrepTableRow(week: 2, phase: 'GPP (Build)', volume: '48 balls · 8 Overs', gymIntensity: '67.5% 1RM', focus: 'Unilateral lower-body hypertrophy, anti-rotation core endurance, extensive pogo hops.'),
  PrepTableRow(week: 3, phase: 'GPP (Volume Peak)', volume: '60 balls · 10 Overs', gymIntensity: '70% 1RM', focus: 'Tissue tolerance, repeat-sprint ability, shoulder/scapular stabiliser volume.'),
  PrepTableRow(week: 4, phase: 'GPP (Planned Deload)', volume: '42 balls · 7 Overs', gymIntensity: '60% 1RM', focus: 'Volume cut ~30%: Spinal decompression, hip/thoracic mobility, technical check.'),
  PrepTableRow(week: 5, phase: 'SPP (Force Accumulation)', volume: '66 balls · 11 Overs', gymIntensity: '77.5–80% 1RM', focus: 'Shift to maximal strength (bilateral hinges/squats), med-ball rotational power.'),
  PrepTableRow(week: 6, phase: 'SPP (Strength Build)', volume: '78 balls · 13 Overs', gymIntensity: '82.5% 1RM', focus: 'Front-foot plant eccentric braking (heavy split squats/isometrics), sprint acceleration.'),
  PrepTableRow(week: 7, phase: 'SPP (Peak Force)', volume: '90 balls · 15 Overs', gymIntensity: '85% 1RM', focus: 'Peak maximal strength (3–5 rep sets); delivery stride approach velocity.'),
  PrepTableRow(week: 8, phase: 'SPP (Consolidation Deload)', volume: '60 balls · 10 Overs', gymIntensity: '70% 1RM', focus: 'Brief mid-SPP reload: Prevents lumbar bone stress; short explosive contrast sets.'),
  PrepTableRow(week: 9, phase: 'Pre-Comp (Specific Overload)', volume: '108 balls · 18 Overs', gymIntensity: '55–65% 1RM / PAP', focus: 'Peak chronic bowling volume; spell density (3 × 2-over spells at 100% match intent).'),
  PrepTableRow(week: 10, phase: 'Pre-Comp (Match Simulation)', volume: '96 balls · 16 Overs', gymIntensity: '50–60% (High Velocity)', focus: 'Match scenarios (Death overs, powerplay field restrictions); bar speed > 1.0 m/s.'),
  PrepTableRow(week: 11, phase: 'Pre-Comp (Taper Phase 1)', volume: '72 balls · 12 Overs', gymIntensity: '75% 1RM (Low Reps)', focus: 'Volume drops ~25%: High intensity, full run-up velocity, minimal fatigue carryover.'),
  PrepTableRow(week: 12, phase: 'Pre-Comp (Taper & Prime)', volume: '54 balls · 9 Overs', gymIntensity: '80% (Neural Primer)', focus: 'Sharp taper: 2 micro-spells; low volume, max speed; CNS primed for competition.'),
  PrepTableRow(week: null, phase: 'Competition (Matches)', volume: '72–96 balls · 12–16 Overs', gymIntensity: '80–85% (Microdose)', focus: 'Match execution; 1–2 gym maintenance sets (2–3 reps); post-match recovery.'),
  PrepTableRow(week: null, phase: 'Competition (Matches)', volume: '72–96 balls · 12–16 Overs', gymIntensity: '80–85% (Microdose)', focus: 'Tournament performance; soft-tissue flushes; monitoring daily shoulder IR/ER ROM.'),
  PrepTableRow(week: null, phase: 'Post-Comp (Active Flush)', volume: '0 balls · 0 Overs', gymIntensity: '50% 1RM (Off-Feet)', focus: 'Active recovery, hydrotherapy, cycling flushes, zero spinal impact.'),
  PrepTableRow(week: null, phase: 'Post-Comp (Screen & Reset)', volume: '0 balls · 0 Overs', gymIntensity: 'Unloaded / Mobility', focus: 'Musculoskeletal screening, hip/lumbar assessment, baseline preparation for next cycle.'),
];

List<PrepTableRow> tableFor(PrepFormat format) =>
    format == PrepFormat.days ? kDaysFormatTable : kT20FormatTable;

/// The fixed Competition + Post-Competition reference rows, in table order.
List<PrepTableRow> competitionRows(PrepFormat format) =>
    tableFor(format).where((r) => r.week == null).toList();

/// The single numbered row for `week` (1-12), or null if out of range.
PrepTableRow? rowForWeek(PrepFormat format, int week) {
  for (final r in tableFor(format)) {
    if (r.week == week) return r;
  }
  return null;
}

/// weeksForPreparation, kept at full precision (not rounded) —
/// ((start − current) in days / 7) − 1.
double weeksForPreparation(DateTime currentDate, DateTime startDate) {
  final days = startDate.difference(currentDate).inMilliseconds / Duration.millisecondsPerDay;
  return (days / 7) - 1;
}

String protocolFor(double weeks) {
  if (weeks < 0.1) return 'Tapering & Priming Protocol';
  if (weeks < 3.1) return 'Pre Competition Phase';
  return 'Standard Periodization (GPP + SPP)';
}
