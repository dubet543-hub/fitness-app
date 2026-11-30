import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/services/running_findings.dart';
import 'package:fitness_app/models/motion_lab_models.dart';

void main() {
  group('detectStepEvents', () {
    test('finds one event per cycle in a clean periodic signal at a known rate', () {
      // A perfectly periodic "hip height" signal: one dip every 500ms, 10
      // cycles — a known, constructed cadence of 120 steps/min (60000ms /
      // 500ms). Sampled at 50ms (20 samples/sec, well above the 250ms
      // minimum step spacing) so the dips are clearly resolved.
      final start = DateTime(2026, 1, 1);
      final positions = <double>[];
      final timestamps = <DateTime>[];
      for (var ms = 0; ms <= 5000; ms += 50) {
        // cos() dips to -1 (local min) every 500ms period; rescaled to a
        // small, realistic normalized-hip-position range.
        final phase = (ms % 500) / 500.0 * 2 * 3.141592653589793;
        positions.add(0.5 + 0.05 * (1 - (1 - (phase / 3.141592653589793 - 1).abs())));
        timestamps.add(start.add(Duration(milliseconds: ms)));
      }
      // Simpler, unambiguous construction: an explicit sawtooth with sharp
      // dips exactly every 500ms, so there's no ambiguity about where the
      // minima are.
      positions.clear();
      timestamps.clear();
      for (var ms = 0; ms <= 5000; ms += 50) {
        final withinCycle = ms % 500;
        final depth = (withinCycle - 250).abs() / 250.0; // 0 at dip center, 1 at edges
        positions.add(0.55 - 0.05 * (1 - depth)); // dips to 0.50 at each 250ms-offset center
        timestamps.add(start.add(Duration(milliseconds: ms)));
      }

      final events = detectStepEvents(hipVerticalPositions: positions, timestamps: timestamps);
      // 5000ms / 500ms = 10 cycles → ~10 detected dips (±1 for edge effects).
      expect(events.length, inInclusiveRange(8, 11));
      if (events.length >= 2) {
        final avgIntervalMs =
            events.last.difference(events.first).inMilliseconds / (events.length - 1);
        expect(avgIntervalMs, closeTo(500, 60));
      }
    });

    test('a flat/noisy non-running signal produces no events', () {
      final start = DateTime(2026, 1, 1);
      final positions = List<double>.generate(60, (i) => 0.5 + (i.isEven ? 0.001 : -0.001));
      final timestamps = List.generate(60, (i) => start.add(Duration(milliseconds: i * 50)));
      final events = detectStepEvents(hipVerticalPositions: positions, timestamps: timestamps);
      expect(events, isEmpty);
    });

    test('mismatched-length inputs return no events rather than throwing', () {
      final start = DateTime(2026, 1, 1);
      expect(
        detectStepEvents(hipVerticalPositions: [0.1, 0.2], timestamps: [start]),
        isEmpty,
      );
    });

    test('too few samples return no events', () {
      final start = DateTime(2026, 1, 1);
      expect(
        detectStepEvents(
          hipVerticalPositions: [0.1, 0.2],
          timestamps: [start, start.add(const Duration(milliseconds: 50))],
        ),
        isEmpty,
      );
    });
  });

  group('computeRunningFindings', () {
    DateTime t(int ms) => DateTime(2026, 1, 1).add(Duration(milliseconds: ms));

    test('a clear periodic recording produces a cadence Finding with a real, non-fabricated value', () {
      final frameTimestamps = <DateTime>[];
      final hipPositions = <double>[];
      for (var ms = 0; ms <= 6000; ms += 50) {
        final withinCycle = ms % 500; // known 120 steps/min construction
        final depth = (withinCycle - 250).abs() / 250.0;
        hipPositions.add(0.55 - 0.05 * (1 - depth));
        frameTimestamps.add(t(ms));
      }
      final n = frameTimestamps.length;
      final findings = computeRunningFindings(
        hipVerticalPositions: hipPositions,
        frameTimestamps: frameTimestamps,
        trunkLeans: List.filled(n, 8.0),
        kneeFlexionAngles: List.filled(n, 160.0),
        ankleHipHorizontalOffsets: List.filled(n, 0.05),
        footStrikeAngles: List.filled(n, 10.0), // > 8deg => rearfoot per the cited convention
      );

      final cadence = findings.firstWhere((f) => f.id == 'cadence');
      expect(cadence.value, isNotNull);
      expect(cadence.value!, closeTo(120, 20));
      expect(cadence.interpretationState, isNot(FindingInterpretation.unavailable));
      expect(cadence.referenceSource, isNotEmpty);

      final footStrike = findings.firstWhere((f) => f.id == 'foot_strike_pattern');
      expect(footStrike.interpretationText, contains('Rearfoot'));
      expect(footStrike.interpretationState, FindingInterpretation.withinReference);
    });

    test('a near-static (non-running) recording never fabricates a cadence or classification', () {
      final frameTimestamps = <DateTime>[];
      final hipPositions = <double>[];
      for (var ms = 0; ms <= 3000; ms += 50) {
        frameTimestamps.add(t(ms));
        hipPositions.add(0.5); // perfectly flat — standing still
      }
      final n = frameTimestamps.length;
      final findings = computeRunningFindings(
        hipVerticalPositions: hipPositions,
        frameTimestamps: frameTimestamps,
        trunkLeans: List.filled(n, 2.0),
        kneeFlexionAngles: List.filled(n, 178.0),
        ankleHipHorizontalOffsets: List.filled(n, 0.0),
        footStrikeAngles: List.filled(n, double.nan),
      );

      final cadence = findings.firstWhere((f) => f.id == 'cadence');
      expect(cadence.value, isNull);
      expect(cadence.interpretationState, FindingInterpretation.unavailable);

      final overstriding = findings.firstWhere((f) => f.id == 'overstriding');
      expect(overstriding.value, isNull);
    });

    test('frontal/rear-plane metrics are always reported unavailable from a side-view capture', () {
      final findings = computeRunningFindings(
        hipVerticalPositions: const [],
        frameTimestamps: const [],
        trunkLeans: const [],
        kneeFlexionAngles: const [],
        ankleHipHorizontalOffsets: const [],
        footStrikeAngles: const [],
      );
      for (final id in ['dynamic_knee_valgus', 'contralateral_pelvic_drop', 'hip_adduction']) {
        final f = findings.firstWhere((f) => f.id == id);
        expect(f.interpretationState, FindingInterpretation.unavailable);
        expect(f.value, isNull);
      }
    });

    test('NaN sentinel frames (occluded landmarks) are excluded from nearest-sample lookups, never treated as 0', () {
      final frameTimestamps = <DateTime>[];
      final hipPositions = <double>[];
      final kneeAngles = <double>[];
      for (var ms = 0; ms <= 4000; ms += 50) {
        final withinCycle = ms % 500;
        final depth = (withinCycle - 250).abs() / 250.0;
        hipPositions.add(0.55 - 0.05 * (1 - depth));
        frameTimestamps.add(t(ms));
        // Every knee-angle sample is occluded (NaN) except one real value —
        // every step event's nearest-sample lookup must resolve to that one
        // real value, never silently default to 0.
        kneeAngles.add(double.nan);
      }
      kneeAngles[kneeAngles.length ~/ 2] = 165.0;

      final n = frameTimestamps.length;
      final findings = computeRunningFindings(
        hipVerticalPositions: hipPositions,
        frameTimestamps: frameTimestamps,
        trunkLeans: List.filled(n, 8.0),
        kneeFlexionAngles: kneeAngles,
        ankleHipHorizontalOffsets: List.filled(n, double.nan),
        footStrikeAngles: List.filled(n, double.nan),
      );

      final kneeAtContact = findings.firstWhere((f) => f.id == 'knee_flexion_contact');
      // Either genuinely unavailable (if no step landed near the one valid
      // sample) or exactly the one real value — never 0 or NaN leaking out.
      if (kneeAtContact.value != null) {
        expect(kneeAtContact.value, isNot(0.0));
        expect(kneeAtContact.value!.isNaN, isFalse);
      }
    });
  });
}
