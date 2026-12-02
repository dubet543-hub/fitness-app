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
 * Acute Load — a 7-day-equivalent EWMA (lambda = 2/(7+1) = 0.25), Chronic
 * Load a 29-day-equivalent EWMA (lambda = 2/29), both stepped across EVERY
 * calendar day from the first session day to today inclusive — a day with
 * no logged session steps the EWMA with load = 0, exactly like a real
 * zero-load day, rather than being skipped. This is a deliberate choice
 * (explicitly requested, reversing this function's earlier "never
 * zero-pad a missing day" behavior): a rest day, missed session, or
 * wellness-only check-in now pulls both acute and chronic load down in
 * real time, so returning from any gap shows as a spike against a
 * correctly-lowered chronic baseline instead of against a frozen
 * pre-gap one.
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

  // Contiguous day grid: first session day → today (inclusive) — every day
  // in it now gets an EWMA step, below.
  const firstOrd = Math.min(...sessions.map(s => dayOrdinal(s.date)));
  const lastOrd  = Math.max(firstOrd, dayOrdinal(now));
  const dayCount = lastOrd - firstOrd + 1;

  const loads = new Array(dayCount).fill(0);
  for (const s of sessions) {
    const i = dayOrdinal(s.date) - firstOrd;
    if (i >= 0 && i < dayCount) {
      loads[i] += s.totalLoad || 0;
    }
  }

  const acuteLambda = 2 / (7 + 1); // 0.25
  const chronicLambda = 2 / 29;
  let acute = 0, chronic = 0;
  let acuteLoad = 0, chronicLoad = 0, acwr = 0, sigma = 0, zScore = 0;
  let sum = 0, sumSq = 0, n = 0; // running population variance over EVERY grid day's load

  for (let i = 0; i < dayCount; i++) {
    const load = loads[i];

    // Step [zero-pad] — every day steps the EWMA now, including load = 0
    // days; day 0 (the first session's day) still seeds both series with
    // its own load, same base case as before.
    acute   = i === 0 ? load : (load * acuteLambda + acute * (1 - acuteLambda));
    chronic = i === 0 ? acute : (acute * chronicLambda + chronic * (1 - chronicLambda));

    sum += load;
    sumSq += load * load;
    n++;

    const mean = sum / n;
    const variance = Math.max(0, sumSq / n - mean * mean);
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
