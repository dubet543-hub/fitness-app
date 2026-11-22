// ─── Shared performance metrics ─────────────────────────────────────────────
//
// These helpers mirror the Flutter app's lib/services/dashboard_metrics.dart and
// lib/screens/player_stats_screen.dart so the admin dashboard reports the SAME
// numbers athletes see in the app. Keep the two in sync when either changes.

/** Session RPE-style exertion on a fixed 0–10 scale, derived from load. */
function exertion(load) {
  const l = load || 0;
  return l > 0 ? Math.min(10, 2.087 * Math.log(l / 50 + 1) + 2) : 2;
}

/**
 * ACWR "optimality" on a 0–1 scale: peaks at the ~1.05 sweet spot and falls off
 * as the acute:chronic ratio drifts toward detraining (<0.8) or spikes (>1.3).
 */
function loadBalance(acwr) {
  return Math.max(0, Math.min(1, 1 - Math.abs((acwr || 0) - 1.05) / 1.05));
}

/**
 * Composite performance = 60% recovery readiness + 40% training-load balance.
 * @param {number} readinessFraction  readiness as a 0–1 fraction
 * @param {number} acwr               acute:chronic workload ratio
 * @returns {number} performance as a 0–1 fraction
 */
function performance(readinessFraction, acwr) {
  const r = Math.max(0, Math.min(1, readinessFraction || 0));
  return Math.max(0, Math.min(1, 0.6 * r + 0.4 * loadBalance(acwr)));
}

/** ACWR interpretation zone — labels match the app's player_stats_screen. */
function acwrZone(acwr) {
  const v = acwr || 0;
  if (v <= 0)   return { label: 'No Data',      level: 'none',    color: '#94A3B8' };
  if (v < 0.8)  return { label: 'Undertraining', level: 'low',     color: '#448AFF' };
  if (v <= 1.3) return { label: 'Sweet Spot',    level: 'optimal', color: '#69F0AE' };
  if (v <= 1.5) return { label: 'Caution',       level: 'caution', color: '#FFAB40' };
  return { label: 'Danger Zone', level: 'danger', color: '#FF5252' };
}

/** Athlete is flagged when workload spikes (ACWR > 1.5) or readiness is low (<25%). */
function isFlagged({ acwr = 0, readinessPercent = 100 } = {}) {
  return acwr > 1.5 || readinessPercent < 25;
}

function round(n, dp = 1) {
  const f = 10 ** dp;
  return Math.round((n || 0) * f) / f;
}

/** UTC day ordinal (days since epoch) — DST-immune calendar-day key. */
function dayOrdinal(dt) {
  const d = new Date(dt);
  return Math.floor(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()) / 86400000);
}

/**
 * ACWR / load summary from a session history (each with `date` and `totalLoad`,
 * any order).
 *
 * Acute Load — rewritten to match the reference Google Sheets formula
 * exactly (see the spec for this change): a 7-day-equivalent EWMA
 * (lambda = 2/(7+1) = 0.25) stepped ONLY across calendar days that actually
 * have a recorded session, grouped and summed per day, sorted
 * chronologically — never zero-padded for a day with no session. The
 * first recorded day seeds the EWMA with its own load, matching the
 * sheet's REDUCE(... idx=1, curr_load ...) base case.
 *
 * Chronic Load's own formula/lambda (2/29) is UNCHANGED, but it now steps
 * in lockstep with acute — also only on recorded days — since there is no
 * longer an acute value defined for a non-recorded day to feed it; this is
 * the one change "required for consistency" Phase 6 anticipates, not a
 * redefinition of chronic's own math.
 *
 * Still bucketed onto a contiguous per-CALENDAR-DAY grid for the RETURNED
 * per-day display series (so every existing chart keeps one point per day,
 * zero regression there) — acute/chronic/ACWR simply CARRY FORWARD the
 * last computed value on a non-recorded day, rather than running a new,
 * spec-violating EWMA step with a phantom zero. `load` for a non-recorded
 * day is still its real (zero) value — that's a different, legitimate
 * concept ("what was logged that day") from "the current acute workload
 * level", which conventionally persists between sessions.
 *
 * (Grid/grouping days are keyed in UTC; the app keys in device-local time,
 * so results agree up to the athlete/server timezone offset at a day
 * boundary — pre-existing, documented behaviour, unchanged by this.)
 *
 * @param {Array}  sessions  session docs (needs `date`, `totalLoad`)
 * @param {Date}   [now]     grid end (defaults to current server time)
 */
function loadSummary(sessions, now = new Date()) {
  if (!sessions || !sessions.length) {
    return { acuteLoad: 0, chronicLoad: 0, acwr: 0, stdDev: 0, zScore: 0,
             targetLow: 0, targetHigh: 0, totalSessions: 0 };
  }

  // Contiguous day grid: first session day → today (inclusive) — for the
  // display series only; the EWMA math below walks recorded days alone.
  const firstOrd = Math.min(...sessions.map(s => dayOrdinal(s.date)));
  const lastOrd  = Math.max(firstOrd, dayOrdinal(now));
  const dayCount = lastOrd - firstOrd + 1;

  const loads = new Array(dayCount).fill(0);
  const recorded = new Array(dayCount).fill(false);
  for (const s of sessions) {
    const i = dayOrdinal(s.date) - firstOrd;
    if (i >= 0 && i < dayCount) {
      loads[i] += s.totalLoad || 0;
      recorded[i] = true;
    }
  }

  const acuteLambda = 2 / (7 + 1); // 0.25 — matches the sheet's `lambda`
  const chronicLambda = 2 / 29;    // unchanged
  let acute = 0, chronic = 0;
  let seeded = false;
  let acuteLoad = 0, chronicLoad = 0, acwr = 0, sigma = 0, zScore = 0;
  let sum = 0, sumSq = 0, n = 0; // running population variance over RECORDED days' loads only

  for (let i = 0; i < dayCount; i++) {
    const load = loads[i];

    if (recorded[i]) {
      acute = seeded ? (load * acuteLambda + acute * (1 - acuteLambda)) : load;
      seeded = true;
      chronic = n === 0 ? acute : acute * chronicLambda + chronic * (1 - chronicLambda);

      sum += load;
      sumSq += load * load;
      n++;
    }
    // else: a day with no recorded session — acute/chronic carry forward
    // unchanged (no new EWMA step), exactly as a "missing day must not
    // automatically contribute a zero" requires.

    const mean = n === 0 ? 0 : sum / n;
    const variance = n === 0 ? 0 : Math.max(0, sumSq / n - mean * mean);
    sigma = Math.sqrt(variance);

    acuteLoad   = acute;
    chronicLoad = chronic;
    acwr        = chronicLoad > 0 ? acuteLoad / chronicLoad : 0;
    zScore      = sigma === 0 ? 0 : (load - chronicLoad) / sigma;
  }

  return {
    // Step [EWMA fix] — NOT rounded: the reference spec requires the exact
    // value (e.g. 168.75), and "do not round intermediate calculations,
    // only round for display" means the display layer's job, not this
    // one's. round()'s own default (1dp) would have silently turned
    // 168.75 into 168.8.
    acuteLoad:    acuteLoad,
    chronicLoad:  chronicLoad,
    acwr:         round(acwr, 2),
    stdDev:       round(sigma),
    zScore:       round(zScore, 2),
    targetLow:    Math.round(chronicLoad * 0.8),
    targetHigh:   Math.round(chronicLoad * 1.3),
    totalSessions: sessions.length,
  };
}

module.exports = { exertion, loadBalance, performance, acwrZone, isFlagged, round, loadSummary };
