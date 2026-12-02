// Verification for the 7-Day Acute Training Load EWMA —
// AthleteMetricsService.computeFromSessions, matched directly against
// backend/test-acute-load-ewma.js's worked examples (same fixtures and
// expected values, since both implementations must agree bit-for-bit).
//
// Step [zero-pad]: every calendar day now steps the EWMA, including a day
// with no logged session (load = 0) — see dashboard_metrics.dart's header
// comment for why.

import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/services/dashboard_metrics.dart';

Map<String, dynamic> session(String isoDate, {required num totalLoad}) =>
    {'date': isoDate, 'totalLoad': totalLoad};

void main() {
  group('Example 1 — three consecutive recorded days, no gaps:', () {
    test('100, 200, 300 → acute 100, 125, 168.75 exactly (not rounded away)', () {
      final sessions = [
        session('2026-11-01T09:00:00', totalLoad: 100),
        session('2026-11-02T09:00:00', totalLoad: 200),
        session('2026-11-03T09:00:00', totalLoad: 300),
      ];
      final m = AthleteMetricsService.computeFromSessions(sessions, now: DateTime(2026, 11, 3, 18));
      expect(m.total[0].acute, 100.0);
      expect(m.total[1].acute, 125.0);
      expect(m.total[2].acute, 168.75);
    });
  });

  group('Example 2 — a missing day now steps the EWMA with load = 0:', () {
    test('Day1=100, Day2=no session (= 0), Day3=200 → Day3 acute is 106.25', () {
      final sessions = [
        session('2026-11-01T09:00:00', totalLoad: 100),
        session('2026-11-03T09:00:00', totalLoad: 200), // Nov 2 has no session
      ];
      final m = AthleteMetricsService.computeFromSessions(sessions, now: DateTime(2026, 11, 3, 18));
      expect(m.total.length, 3, reason: 'the display grid still has one point for Nov 2');
      expect(m.total[1].load, 0.0, reason: "Nov 2's LOAD is genuinely 0");
      expect(m.total[1].acute, 75.0, reason: '0*0.25 + 100*0.75 — a real zero-load step, not carried forward');
      expect(m.total[2].acute, 106.25, reason: '200*0.25 + 75*0.75');
    });
  });

  group('Example 3 — two sessions on the same day are summed into one recorded day:', () {
    test('60 + 40 on day 1 = 100; next recorded day 200 → 100, then 125', () {
      final sessions = [
        session('2026-11-01T08:00:00', totalLoad: 60),
        session('2026-11-01T17:00:00', totalLoad: 40), // same calendar day
        session('2026-11-02T09:00:00', totalLoad: 200),
      ];
      final m = AthleteMetricsService.computeFromSessions(sessions, now: DateTime(2026, 11, 2, 18));
      expect(m.total[0].load, 100.0, reason: 'same-day sessions summed before the EWMA ever sees them');
      expect(m.total[0].acute, 100.0);
      expect(m.total[1].acute, 125.0);
    });
  });

  group('Cross-check against backend/test-acute-load-ewma.js\'s long-history case:', () {
    test('several gaps of different lengths zero-pad every empty day in between', () {
      final sessions = [
        session('2026-09-01T09:00:00', totalLoad: 100),
        session('2026-09-10T09:00:00', totalLoad: 300), // 9-day gap: 8 zero-load days
        session('2026-09-11T09:00:00', totalLoad: 50),
        session('2026-10-01T09:00:00', totalLoad: 400), // 20-day gap: 19 zero-load days
      ];
      final m = AthleteMetricsService.computeFromSessions(sessions, now: DateTime(2026, 10, 1, 18));
      // Exact value verified against backend/utils/metrics.js's loadSummary()
      // for the identical fixture — both implementations must agree.
      expect(m.total.last.acute, closeTo(100.23587902981872, 1e-9));
    });
  });
}
