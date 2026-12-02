import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/services/dashboard_metrics.dart';

// ─── Formula-fidelity tests for AthleteMetricsService.computeFromSessions ───
//
// Pins the rolling-workload math to the canonical implementation in
// backend/utils/metrics.js (loadSummary / exertion / loadBalance /
// performance), evaluated on the app's contiguous per-day grid:
//
//   acute_0   = load_0                                         (EWMA seed)
//   acute_i   = load_i·λ + acute_{i-1}·(1−λ),  λ = 0.25         (i > 0)
//   chronic_0 = acute_0                                        (EWMA seed)
//   chronic_i = acute_i·λ + chronic_{i-1}·(1−λ),  λ = 2/29
//   acwr_i    = acute_i / chronic_i   (0 when chronic_i == 0)
//   z_last    = (load_last − chronic_last) / populationσ(all day loads)
//
// Step [zero-pad]: EVERY calendar day in the grid steps the EWMA now,
// including a day with no logged session (load = 0) — a day with nothing
// recorded is treated as a real zero-load day, not skipped/carried forward.
//
// Every expected number below is derived by hand in the comments so a future
// formula change fails loudly against auditable arithmetic.
//
// All fixture dates live in July 2026: no timezone observes a DST transition
// that month, so local-midnight day arithmetic is stable wherever CI runs.

/// Builds a session map shaped like the backend TrainingSession JSON.
Map<String, dynamic> session(
  String isoDate, {
  num? primaryLoad,
  num? secondaryLoad,
  num? skillLoad,
  num? totalLoad,
  num? sleep,
  num? wellness,
  num? soreness,
  num? fatigue,
  String? sleepTimeToBed,
  String? sleepWakeUpTime,
}) =>
    <String, dynamic>{
      'date': isoDate,
      'primaryLoad': ?primaryLoad,
      'secondaryLoad': ?secondaryLoad,
      'skillLoad': ?skillLoad,
      'totalLoad': ?totalLoad,
      'sleep': ?sleep,
      'wellness': ?wellness,
      'soreness': ?soreness,
      'fatigue': ?fatigue,
      'sleepTimeToBed': ?sleepTimeToBed,
      'sleepWakeUpTime': ?sleepWakeUpTime,
    };

void main() {
  group('rolling workload math (backend/utils/metrics.js port)', () {
    // 8 contiguous days, 2026-07-10 .. 2026-07-17, day loads:
    //   [100, 200, 0, 300, 100, 0, 0, 400]
    // Zero days (12th, 15th, 16th) have NO session — the day grid must
    // synthesize them.
    final sessions = [
      session('2026-07-10T09:00:00', totalLoad: 100),
      session('2026-07-11T09:00:00', totalLoad: 200),
      session('2026-07-13T09:00:00', totalLoad: 300),
      session('2026-07-14T09:00:00', totalLoad: 100),
      session('2026-07-17T09:00:00', totalLoad: 400),
    ];
    final m = AthleteMetricsService.computeFromSessions(
      sessions,
      now: DateTime(2026, 7, 17, 18),
    );

    test('contiguous day grid with zero-load days synthesized', () {
      expect(m.total.length, 8);
      expect(m.total.first.d, '10/07');
      expect(m.total.last.d, '17/07');
      expect(m.total.map((p) => p.load).toList(),
          [100, 200, 0, 300, 100, 0, 0, 400]);
      for (var i = 0; i < 8; i++) {
        expect(m.total[i].date, DateTime(2026, 7, 10 + i));
      }
    });

    test('acute = 7-day-equivalent EWMA (λ=0.25), stepped on EVERY day — '
        'the two no-session days (12th, 15th/16th) step with load 0, never carried forward', () {
      // Every day steps now, zero-load days included. Trace (seed = day 0's own load):
      //   a0 = 100                                     (seed)
      //   a1 = 200·0.25 + 100·0.75         = 125
      //   a2 = 0·0.25 + 125·0.75           = 93.75       (no session that day → load 0)
      //   a3 = 300·0.25 + 93.75·0.75       = 145.3125
      //   a4 = 100·0.25 + 145.3125·0.75    = 133.984375
      //   a5 = 0·0.25 + 133.984375·0.75    = 100.48828125
      //   a6 = 0·0.25 + 100.48828125·0.75  = 75.3662109375
      //   a7 = 400·0.25 + 75.3662109375·0.75 = 156.524658203125
      expect(m.total[0].acute, closeTo(100.0, 1e-9));
      expect(m.total[1].acute, closeTo(125.0, 1e-9));
      expect(m.total[2].acute, closeTo(93.75, 1e-9), reason: 'a real zero-load step, not a carried-forward value');
      expect(m.total[3].acute, closeTo(145.3125, 1e-9));
      expect(m.total[6].acute, closeTo(75.3662109375, 1e-9));
      expect(m.total[7].acute, closeTo(156.524658203125, 1e-9));
    });

    test('chronic = EWMA of acute, λ = 2/29, stepped in lockstep with acute (every day)', () {
      // c0 = a0 = 100 (seed)
      expect(m.total[0].chronic, closeTo(100.0, 1e-9));
      // c1 = a1·λ + c0·(1−λ) = 125·(2/29) + 100·(27/29) = 2950/29 = 101.724137931…
      expect(m.total[1].chronic, closeTo(2950 / 29, 1e-9));
      // c2 = a2·λ + c1·(1−λ), a2 = 93.75 (real zero-padded step, not carried forward)
      expect(m.total[2].chronic, closeTo(101.17419738406659, 1e-9));
      // c3 = a3·λ + c2·(1−λ)
      expect(m.total[3].chronic, closeTo(104.21821825413096, 1e-9));
      // c7, continuing the every-day recurrence through a4..a7:
      expect(m.total[7].chronic, closeTo(107.40674416901311, 1e-9));
    });

    test('acwr = acute / chronic', () {
      // Day 0: acute == chronic (seed) → exactly 1.
      expect(m.total[0].acwr, closeTo(1.0, 1e-12));
      // Day 7: 156.524658203125 / 107.40674416901311 = 1.4573075407333913
      expect(m.total[7].acwr, closeTo(1.4573075407333913, 1e-9));
    });

    test('z_last = (load_last − chronic_last) / population σ of ALL grid days\' loads',
        () {
      // Day 0: only one load seen → σ = 0 → z defined as 0.
      expect(m.total[0].z, 0.0);
      // All 8 grid days now contribute to σ (zero-load days included):
      // [100, 200, 0, 300, 100, 0, 0, 400], mean = 1100/8 = 137.5.
      // z = (400 − 107.40674416901311) / popσ(those 8 loads) = 2.077076241383044
      expect(m.total[7].z, closeTo(2.077076241383044, 1e-9));
    });

    test('loadTargets band = chronic × 0.8 .. chronic × 1.3', () {
      final t = m.loadTargets().total;
      // chronic_7 = 107.40674416901311 (above)
      expect(t.chronic, closeTo(107.40674416901311, 1e-9));
      expect(t.low, closeTo(85.9253953352105, 1e-9));
      expect(t.high, closeTo(139.62876741971704, 1e-9));
    });
  });

  group('day-grid gap handling', () {
    test('a 5-day gap up to today yields a 6-day series with zero-padded middles', () {
      final m = AthleteMetricsService.computeFromSessions(
        [
          session('2026-07-17T09:00:00', totalLoad: 50),
          session('2026-07-22T08:30:00', totalLoad: 70),
        ],
        now: DateTime(2026, 7, 22, 12),
      );
      expect(m.total.length, 6); // 17,18,19,20,21,22 July
      expect(m.total.map((p) => p.load).toList(), [50, 0, 0, 0, 0, 70]);
      expect(m.total.first.d, '17/07');
      expect(m.total.last.d, '22/07');
      for (var i = 0; i < 6; i++) {
        expect(m.total[i].date, DateTime(2026, 7, 17 + i));
      }
      // Every middle day now steps with load 0 (seed 50, then four 0.75×
      // decays, then the 70 on the 22nd): a = 29.365234375.
      expect(m.total.last.acute, closeTo(29.365234375, 1e-9));
    });
  });

  group('stream grouping', () {
    test('train = primary+secondary, skill = skillLoad; same-day sessions sum',
        () {
      final m = AthleteMetricsService.computeFromSessions(
        [
          session('2026-07-21T08:00:00',
              primaryLoad: 30, secondaryLoad: 20, skillLoad: 10, totalLoad: 60),
          session('2026-07-21T17:00:00',
              primaryLoad: 5, secondaryLoad: 0, skillLoad: 15, totalLoad: 20),
        ],
        now: DateTime(2026, 7, 21, 20),
      );
      expect(m.train.length, 1);
      expect(m.skill.length, 1);
      expect(m.total.length, 1);
      // train = (30+20) + (5+0) = 55, skill = 10+15 = 25, total = 60+20 = 80
      expect(m.train.single.load, 55);
      expect(m.skill.single.load, 25);
      expect(m.total.single.load, 80);
      // Single-day series: chronic seeds from acute, so acwr is exactly 1 and
      // σ of one sample is 0 → z = 0.
      expect(m.total.single.acwr, 1.0);
      expect(m.total.single.z, 0.0);
    });
  });

  group('recovery points', () {
    final m = AthleteMetricsService.computeFromSessions(
      [
        // Check-in with two of four scores → missing ones default to 3.
        session('2026-07-19T08:00:00', totalLoad: 100, sleep: 2, wellness: 4),
        // Load-only day: no wellness fields → no recovery point.
        session('2026-07-20T08:00:00', totalLoad: 50),
        // Full check-in, best possible scores.
        session('2026-07-21T08:00:00',
            sleep: 1, wellness: 1, soreness: 1, fatigue: 1),
      ],
      now: DateTime(2026, 7, 21, 12),
    );

    test('only days with wellness fields produce points', () {
      expect(m.recovery.length, 2);
      expect(m.recovery[0].date, DateTime(2026, 7, 19));
      expect(m.recovery[1].date, DateTime(2026, 7, 21));
      expect(m.total.length, 3); // the load grid still spans 19..21
    });

    test('missing individual scores default to 3 (neutral)', () {
      expect(m.recovery[0].sleep, 2);
      expect(m.recovery[0].wellness, 4);
      expect(m.recovery[0].soreness, 3);
      expect(m.recovery[0].fatigue, 3);
    });

    test('readinessPct matches the backend readinessPercent formula', () {
      // Backend: ((5−sl)+(5−wl)+(5−so)+(5−fa))/16, defaults 3.
      // Point 0: ((5−2)+(5−4)+(5−3)+(5−3))/16 = (3+1+2+2)/16 = 8/16 = 0.5
      // App form: (5 − (2+4+3+3)/4)/4 = (5 − 3)/4 = 0.5   — identical.
      expect(m.recovery[0].readinessPct, closeTo(0.5, 1e-12));
      // Point 1: (5 − (1+1+1+1)/4)/4 = (5 − 1)/4 = 1.0
      expect(m.recovery[1].readinessPct, closeTo(1.0, 1e-12));
    });
  });

  group('sleep nights', () {
    test('kept only when both bed and wake times parse as HH:MM', () {
      final m = AthleteMetricsService.computeFromSessions(
        [
          // No colon in bed time → malformed → skipped.
          session('2026-07-18T08:00:00',
              sleepTimeToBed: '2230', sleepWakeUpTime: '06:00'),
          // Valid pair → kept.
          session('2026-07-19T08:00:00',
              sleepTimeToBed: '22:30', sleepWakeUpTime: '06:15'),
          // Hour 25 / minute 99 out of range → skipped.
          session('2026-07-20T08:00:00',
              sleepTimeToBed: '25:99', sleepWakeUpTime: '06:00'),
          // Wake time missing → skipped.
          session('2026-07-21T08:00:00', sleepTimeToBed: '22:00'),
        ],
        now: DateTime(2026, 7, 21, 12),
      );
      expect(m.sleep.length, 1);
      final night = m.sleep.single;
      expect(night.d, '19/07');
      // 22:30 → 22·60+30 = 1350 minutes; 06:15 → 6·60+15 = 375 minutes.
      expect(night.timeToBed, 1350);
      expect(night.wokeUp, 375);
      // Latency is not logged, so fell-asleep == bedtime.
      expect(night.fellAsleep, 1350);
      // Sleep time wraps midnight: (375 − 1350) mod 1440 = 465 min = 7h45m.
      expect(night.sleepMinutes, 465);
    });
  });

  group('empty input', () {
    test('no sessions → AthleteMetrics.empty', () {
      final m = AthleteMetricsService.computeFromSessions(
        const [],
        now: DateTime(2026, 7, 22),
      );
      expect(m.train, isEmpty);
      expect(m.skill, isEmpty);
      expect(m.total, isEmpty);
      expect(m.recovery, isEmpty);
      expect(m.sleep, isEmpty);
      expect(m.hasLoadData, isFalse);
      expect(m.hasRecoveryData, isFalse);
      expect(m.hasData, isFalse);
    });

    test('sessions with unparseable dates are ignored', () {
      final m = AthleteMetricsService.computeFromSessions(
        [
          <String, dynamic>{'date': 'not-a-date', 'totalLoad': 100},
          <String, dynamic>{'totalLoad': 200}, // no date at all
        ],
        now: DateTime(2026, 7, 22),
      );
      expect(m.hasData, isFalse);
      expect(m.total, isEmpty);
    });

    test('homeMetrics() on empty does not throw and returns the idle state',
        () {
      final h = AthleteMetrics.empty.homeMetrics();
      expect(h.performancePct, 0.0);
      expect(h.recoveryPct, 0.0);
      expect(h.todayExertion, 0.0); // nothing logged today reads 0, not the floor
      expect(h.performanceTrend, isEmpty);
    });
  });

  group('homeMetrics ring math', () {
    // Three consecutive days, check-in AND load every day, last one "today":
    //   20/07: load 100, scores all 2 → readiness (5−2)/4 = 0.75
    //   21/07: load 200, scores all 4 → readiness (5−4)/4 = 0.25
    //   22/07: load 150, scores all 3 → readiness (5−3)/4 = 0.50
    final m = AthleteMetricsService.computeFromSessions(
      [
        session('2026-07-20T08:00:00',
            totalLoad: 100, sleep: 2, wellness: 2, soreness: 2, fatigue: 2),
        session('2026-07-21T08:00:00',
            totalLoad: 200, sleep: 4, wellness: 4, soreness: 4, fatigue: 4),
        session('2026-07-22T08:00:00',
            totalLoad: 150, sleep: 3, wellness: 3, soreness: 3, fatigue: 3),
      ],
      now: DateTime(2026, 7, 22, 12),
    );
    final h = m.homeMetrics();

    test("recoveryPct = today's readiness check-in", () {
      // 22/07 ("today"): scores all 3 → readiness (5−3)/4 = 0.50
      expect(h.recoveryPct, closeTo(0.5, 1e-12));
    });

    test("recoveryPct tracks today alone, not the 7-day mean", () {
      // Two bad days then a strong "today": the ring shows today's 0.75,
      // not the (0.25 + 0.25 + 0.75)/3 = 0.416… weekly average.
      final m2 = AthleteMetricsService.computeFromSessions(
        [
          session('2026-07-20T08:00:00',
              totalLoad: 100, sleep: 4, wellness: 4, soreness: 4, fatigue: 4),
          session('2026-07-21T08:00:00',
              totalLoad: 100, sleep: 4, wellness: 4, soreness: 4, fatigue: 4),
          session('2026-07-22T08:00:00',
              totalLoad: 100, sleep: 2, wellness: 2, soreness: 2, fatigue: 2),
        ],
        now: DateTime(2026, 7, 22, 12),
      );
      expect(m2.homeMetrics().recoveryPct, closeTo(0.75, 1e-12));
    });

    test('performancePct = dailyPerformancePct(today readiness, today exertion)', () {
      // 22/07 ("today"): readiness = 0.50, load 150 → exertion 4.893196331657212
      //   normExertion = (4.893196331657212 − 2)/8 = 0.361649541457151
      //   delta = 0.361649541457151 − 0.50 = −0.138350458542849 (underreaching)
      //   penalty = 0.8·delta² = 0.8 × 0.019140847… = 0.015312678…
      //   performance = 1 − 0.015312678… = 0.984687320…
      expect(h.performancePct, closeTo(0.9846873204967869, 1e-9));
    });

    test('todayExertion = exertion of the latest daily total', () {
      // exertion(150) = 2.087·ln(150/50 + 1) + 2 = 2.087·ln 4 + 2
      //   = 2.087 × 1.386294361 + 2 = 2.893196332 + 2 = 4.893196332
      expect(h.todayExertion, closeTo(4.893196331657212, 1e-9));
    });

    test('trend is dailyPerformancePct per check-in day; last element equals the ring', () {
      // Per check-in day, r = that day's own readiness, ex = that day's own
      // total-series exertion (load [100, 200, 150] → exertion
      // [4.2928038…, 5.3588969…, 4.8931963…]):
      //   20/07: r=0.75, ex=4.2928038… → perf 0.8282087… → ×100 round → 83
      //   21/07: r=0.25, ex=5.3588969… → perf 0.9624909… → ×100 round → 96
      //   22/07: r=0.50, ex=4.8931963… → perf 0.9846873… → ×100 round → 98
      expect(h.performanceTrend, [83.0, 96.0, 98.0]);
      // The last trend point must be the ring value: performancePct×100
      // rounded = round(98.46873…) = 98.
      expect(h.performanceTrend.last,
          (h.performancePct * 100).roundToDouble());
    });
  });

  group('pure helper functions (backend parity)', () {
    test('dailyPerformancePct = 1.0 when exertion exactly matches readiness', () {
      // norm_exertion = (10−2)/8 = 1.0; delta = 1.0 − 1.0 = 0 → penalty 0.
      expect(dailyPerformancePct(1.0, 10.0), 1.0);
      // norm_exertion = (2−2)/8 = 0; delta = 0 − 0 = 0 → penalty 0.
      expect(dailyPerformancePct(0.0, 2.0), 1.0);
    });

    test('dailyPerformancePct penalises overreaching harder than underreaching', () {
      // Same |gap| = 0.2 either side of a norm_exertion of 0.5 (exertion 6.0):
      //   underreaching (readiness 0.7 > exertion): delta = 0.5−0.7 = −0.2
      //     penalty = 0.8·0.2² = 0.032 → performance 0.968
      expect(dailyPerformancePct(0.7, 6.0), closeTo(0.968, 1e-12));
      //   overreaching (readiness 0.3 < exertion): delta = 0.5−0.3 = 0.2
      //     penalty = 1.3·0.2² = 0.052 → performance 0.948
      expect(dailyPerformancePct(0.3, 6.0), closeTo(0.948, 1e-12));
    });

    test('dailyPerformancePct clamps at 0 for an extreme gap', () {
      // norm_exertion = (10−2)/8 = 1.0; delta = 1.0 − 0.0 = 1.0 (fully overreaching)
      // penalty = 1.3·1.0² = 1.3 → 1 − 1.3 = −0.3 → clamps to 0.
      expect(dailyPerformancePct(0.0, 10.0), 0.0);
    });

    test('WorkPoint.exertion matches backend exertion()', () {
      WorkPoint wp(double load) => WorkPoint(
          d: '01/07',
          date: DateTime(2026, 7, 1),
          load: load,
          acute: 0,
          chronic: 0,
          acwr: 0,
          z: 0);
      // Zero load floors at 2 (backend: l > 0 ? … : 2).
      expect(wp(0).exertion, 2.0);
      // exertion(100) = 2.087·ln(100/50 + 1) + 2 = 2.087·ln 3 + 2
      //   = 2.087 × 1.098612289 + 2 = 2.292803846 + 2 = 4.292803846
      expect(wp(100).exertion, closeTo(4.292803846450345, 1e-9));
      // Huge loads cap at 10.
      expect(wp(1e9).exertion, 10.0);
    });
  });
}
