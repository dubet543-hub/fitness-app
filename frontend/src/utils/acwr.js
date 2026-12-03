const ACUTE_LAMBDA = 2 / (7 + 1); // 0.25 — matches backend/utils/metrics.js and dashboard_metrics.dart
const EWMA_LAMBDA = 2 / 29;

export function num(value) {
  return Number(value) || 0;
}

export function dayKey(date) {
  const dt = new Date(date);
  return `${dt.getFullYear()}-${String(dt.getMonth() + 1).padStart(2, '0')}-${String(dt.getDate()).padStart(2, '0')}`;
}

export function sessionTrainingLoad(s) {
  const stored = num(s.primaryLoad) + num(s.secondaryLoad);
  if (stored > 0) return stored;
  return (num(s.primaryDuration) * num(s.primaryRpe))
    + (s.hasSecondary ? num(s.secondaryDuration) * num(s.secondaryRpe) : 0);
}

export function sessionSkillLoad(s) {
  const stored = num(s.skillLoad);
  if (stored > 0) return stored;
  return (num(s.skillDuration) * num(s.skillRpe))
    + (num(s.skillSubDuration) * num(s.skillSubRpe));
}

// Bucketed onto a contiguous per-calendar-day grid — one record per day from
// the first session through `now`, zero-load rest days included — so the
// chronic EWMA below decays through idle days exactly like the app
// (lib/services/dashboard_metrics.dart) and backend/utils/metrics.js. Without
// this, skipping straight from one training day's index to the next
// (ignoring the rest days between them) steps the EWMA once per *session*
// instead of once per *day*, so it converges far faster than it should for
// any athlete who doesn't train every single day.
export function buildDailyRecords(sessions, now = new Date()) {
  if (!sessions.length) return [];
  const byDay = new Map();
  sessions.forEach(s => {
    const key = dayKey(s.date);
    const rec = byDay.get(key) || { trainingLoad: 0, skillLoad: 0, totalLoad: 0, readinessPercent: null };
    const trainingLoad = sessionTrainingLoad(s);
    const skillLoad = sessionSkillLoad(s);
    rec.trainingLoad += trainingLoad;
    rec.skillLoad += skillLoad;
    rec.totalLoad += trainingLoad + skillLoad;
    if (s.readinessPercent != null) rec.readinessPercent = s.readinessPercent;
    byDay.set(key, rec);
  });

  const firstKey = [...byDay.keys()].sort()[0];
  const [fy, fm, fd] = firstKey.split('-').map(Number);
  const cursor = new Date(fy, fm - 1, fd);
  const last = new Date(now); last.setHours(0, 0, 0, 0);

  const days = [];
  for (; cursor <= last; cursor.setDate(cursor.getDate() + 1)) {
    const key = dayKey(cursor);
    const rec = byDay.get(key);
    days.push({
      date: new Date(cursor),
      trainingLoad: rec?.trainingLoad || 0,
      skillLoad: rec?.skillLoad || 0,
      totalLoad: rec?.totalLoad || 0,
      readinessPercent: rec?.readinessPercent ?? null,
    });
  }
  return days;
}

// Day-level exertion (0–10), matching backend/utils/metrics.js's exertion()
// and lib/services/dashboard_metrics.dart's WorkPoint.exertion getter
// exactly — floors at 2 for a zero-load day (not 0), caps at 10. This used
// to be a different, wrong log1000-scale formula that floored at 0; don't
// confuse this with the legitimate, correctly-shared per-SESSION
// `scaledGrade` field (TrainingSession.js, read via `s.scaledGrade`
// elsewhere in this app) — that one really does use the log1000 formula
// and is unrelated to this day-level metric.
export function exertion(load) {
  return load > 0 ? Math.min(10, 2.087 * Math.log(load / 50 + 1) + 2) : 2;
}

// Acute = 7-day-equivalent EWMA (λ = 0.25), chronic = EWMA of acute (λ =
// 2/29) — stepped on EVERY record in the (already zero-padded, see
// buildDailyRecords) day grid, matching backend/utils/metrics.js's
// loadSummary() and lib/services/dashboard_metrics.dart's series() exactly,
// bit for bit. This used to compute a plain trailing-7-day rolling average
// for "acute" instead of a true EWMA, which silently disagreed with both
// the app and the backend admin dashboard — fixed so all three agree.
export function buildFlutterSeries(records, getLoad) {
  if (!records.length) return [];
  let acute = 0, chronic = 0;
  const runningLoads = [];

  return records.map((record, i) => {
    const load = getLoad(record);
    runningLoads.push(load);

    acute = i === 0 ? load : (load * ACUTE_LAMBDA) + (acute * (1 - ACUTE_LAMBDA));
    chronic = i === 0 ? acute : (acute * EWMA_LAMBDA) + (chronic * (1 - EWMA_LAMBDA));

    // Running population std dev of all days' loads so far
    const n = runningLoads.length;
    const mean = runningLoads.reduce((a, b) => a + b, 0) / n;
    const sigma = n > 1
      ? Math.sqrt(runningLoads.map(l => Math.pow(l - mean, 2)).reduce((a, b) => a + b, 0) / n)
      : 0;

    const zScore = sigma === 0 ? 0 : (load - chronic) / sigma;

    return {
      date: record.date,
      load,
      acute,
      chronic,
      acwr: chronic === 0 ? 0 : acute / chronic,
      exertion: exertion(load),
      zScore,
      targetLow: Math.round(chronic * 0.8),
      targetHigh: Math.round(chronic * 1.3),
      readinessPercent: record.readinessPercent,
    };
  });
}

export function computeRollingACWR(sessions) {
  const records = buildDailyRecords(sessions);
  return buildFlutterSeries(records, r => r.totalLoad).map(d => ({
    date: d.date,
    acwr: Math.round(d.acwr * 100) / 100,
  }));
}

export function computeStats(sessions) {
  const records = buildDailyRecords(sessions);
  if (!records.length) return {
    acuteLoad: 0, chronicLoad: 0, acwr: 0,
    lastReadiness: null, zScore: 0, stdDev: 0,
    targetLow: 0, targetHigh: 0,
  };

  // Same true EWMA as buildFlutterSeries — see its comment for why this
  // used to diverge from the app/backend.
  let acute = 0, chronic = 0;
  for (let i = 0; i < records.length; i++) {
    const load = records[i].totalLoad;
    acute = i === 0 ? load : (load * ACUTE_LAMBDA) + (acute * (1 - ACUTE_LAMBDA));
    chronic = i === 0 ? acute : (acute * EWMA_LAMBDA) + (chronic * (1 - EWMA_LAMBDA));
  }

  const loads = records.map(r => r.totalLoad);
  const mean = loads.reduce((a, b) => a + b, 0) / loads.length;
  const sigma = Math.sqrt(loads.map(l => Math.pow(l - mean, 2)).reduce((a, b) => a + b, 0) / loads.length);
  const lastLoad = records[records.length - 1].totalLoad;

  const zScore = sigma === 0 ? 0 : (lastLoad - chronic) / sigma;
  // The grid now runs through today even if nothing's logged yet today, so
  // scan back for the most recent day that actually has a reading.
  const lastReadiness = [...records].reverse().find(r => r.readinessPercent != null)?.readinessPercent ?? null;

  return {
    acuteLoad: Math.round(acute * 10) / 10,
    chronicLoad: Math.round(chronic * 10) / 10,
    acwr: chronic > 0 ? Math.round((acute / chronic) * 100) / 100 : 0,
    lastReadiness,
    zScore: Math.round(zScore * 100) / 100,
    stdDev: Math.round(sigma * 10) / 10,
    targetLow: Math.round(chronic * 0.8),
    targetHigh: Math.round(chronic * 1.3),
  };
}
