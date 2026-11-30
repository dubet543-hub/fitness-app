import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/services/preparation_calendar.dart';

void main() {
  group('weeksForPreparation / protocolFor', () {
    test('documented test case 1: 15 Nov 2026 -> 2 Feb 2027 = 10.29 weeks, Standard Periodization', () {
      final weeks = weeksForPreparation(DateTime(2026, 11, 15), DateTime(2027, 2, 2));
      expect(weeks.toStringAsFixed(2), '10.29');
      expect(protocolFor(weeks), 'Standard Periodization (GPP + SPP)');
    });

    test('documented test case 2: 1 Jun 2026 -> 2 Jun 2026 = -0.86 weeks, Tapering & Priming Protocol', () {
      final weeks = weeksForPreparation(DateTime(2026, 6, 1), DateTime(2026, 6, 2));
      expect(weeks.toStringAsFixed(2), '-0.86');
      expect(protocolFor(weeks), 'Tapering & Priming Protocol');
    });

    test('protocol threshold boundary: exactly 0.1 weeks is NOT Tapering (strict <)', () {
      expect(protocolFor(0.1), 'Pre Competition Phase');
      expect(protocolFor(0.099999), 'Tapering & Priming Protocol');
    });

    test('protocol threshold boundary: exactly 3.1 weeks is NOT Pre Competition (strict <)', () {
      expect(protocolFor(3.1), 'Standard Periodization (GPP + SPP)');
      expect(protocolFor(3.099999), 'Pre Competition Phase');
    });

    test('a negative weeksForPreparation value is preserved exactly, not clamped to 0', () {
      final weeks = weeksForPreparation(DateTime(2027, 1, 1), DateTime(2026, 6, 1));
      expect(weeks < 0, isTrue);
    });

    test('month/year boundary: current date in one year, start in the next', () {
      final weeks = weeksForPreparation(DateTime(2026, 12, 20), DateTime(2027, 1, 10));
      expect(weeks, 2.0); // (21 days / 7) - 1 = 2.0
      expect(protocolFor(weeks), 'Pre Competition Phase');
    });
  });

  group('Days Format table', () {
    test('all 12 numbered weeks present, in order, Wk 1..12', () {
      final numbered = kDaysFormatTable.where((r) => r.week != null).toList();
      expect(numbered.length, 12);
      for (var i = 0; i < numbered.length; i++) {
        expect(numbered[i].week, i + 1);
      }
    });

    test('exactly 4 fixed Competition/Post-Comp rows', () {
      expect(competitionRows(PrepFormat.days).length, 4);
    });

    test('Wk 1 row matches the sheet verbatim', () {
      final r = rowForWeek(PrepFormat.days, 1)!;
      expect(r.phase, 'GPP (Base Accumulation)');
      expect(r.volume, '12–14 Overs');
      expect(r.gymIntensity, '65–70%');
      expect(r.focus, startsWith('Anatomical adaptation'));
    });

    test('Wk 12 (taper) row matches the sheet verbatim', () {
      final r = rowForWeek(PrepFormat.days, 12)!;
      expect(r.phase, 'Pre-Comp (Taper & Priming)');
      expect(r.volume, '24–26 Overs');
      expect(r.gymIntensity, '80% (Microdose)');
    });

    test('Post-Comp (Rehab & Reset) row matches the sheet verbatim', () {
      final r = competitionRows(PrepFormat.days).firstWhere((r) => r.phase == 'Post-Comp (Rehab & Reset)');
      expect(r.volume, '0 Overs (Rest)');
      expect(r.gymIntensity, 'Unloaded / Bodyweight');
    });

    test('week outside 1-12 returns null', () {
      expect(rowForWeek(PrepFormat.days, 0), isNull);
      expect(rowForWeek(PrepFormat.days, 13), isNull);
    });
  });

  group('T20 Format table', () {
    test('all 12 numbered weeks present, in order, Wk 1..12', () {
      final numbered = kT20FormatTable.where((r) => r.week != null).toList();
      expect(numbered.length, 12);
      for (var i = 0; i < numbered.length; i++) {
        expect(numbered[i].week, i + 1);
      }
    });

    test('exactly 4 fixed Competition/Post-Comp rows', () {
      expect(competitionRows(PrepFormat.t20).length, 4);
    });

    test('Wk 1 row matches the sheet verbatim (balls AND overs both present)', () {
      final r = rowForWeek(PrepFormat.t20, 1)!;
      expect(r.phase, 'GPP (Accumulation)');
      expect(r.volume, contains('36 balls'));
      expect(r.volume, contains('6 Overs'));
      expect(r.gymIntensity, '65% 1RM');
    });

    test('Wk 9 (peak chronic volume) row matches the sheet verbatim', () {
      final r = rowForWeek(PrepFormat.t20, 9)!;
      expect(r.phase, 'Pre-Comp (Specific Overload)');
      expect(r.volume, contains('108 balls'));
      expect(r.volume, contains('18 Overs'));
      expect(r.gymIntensity, '55–65% 1RM / PAP');
    });
  });

  test('Days and T20 tables are independent — same week number gives different rows', () {
    final daysRow = rowForWeek(PrepFormat.days, 7)!;
    final t20Row = rowForWeek(PrepFormat.t20, 7)!;
    expect(daysRow.phase, isNot(t20Row.phase));
  });

  test('switching format never mutates the other format\'s table data', () {
    final daysBefore = rowForWeek(PrepFormat.days, 3)!;
    rowForWeek(PrepFormat.t20, 3); // reading T20
    final daysAfter = rowForWeek(PrepFormat.days, 3)!;
    expect(daysAfter.phase, daysBefore.phase);
    expect(daysAfter.volume, daysBefore.volume);
  });
}
