import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/models/motion_lab_models.dart';

// Verification for PostureResults/PostureViewResult — the frontal+sagittal
// dual-view assessment shape, mirroring backend/utils/motionLab.js's
// validatePostureResults/isPostureAssessmentComplete exactly (see
// backend/test-posture-dual-view.js, same fixtures and expected behaviour).

void main() {
  final frontalItem = const PostureResultItem(label: 'Shoulder tilt', value: '2.1°', detail: 'Within normal range');
  final sagittalItem = const PostureResultItem(label: 'Forward head', value: '3.4cm', detail: 'Mild');

  group('Both views present — complete', () {
    test('toJson includes both views', () {
      final r = PostureResults(
        frontal: PostureViewResult(results: [frontalItem]),
        sagittal: PostureViewResult(results: [sagittalItem]),
      );
      expect(r.isComplete, isTrue);
      expect(r.toJson(), {
        'frontal': {'results': [frontalItem.toJson()]},
        'sagittal': {'results': [sagittalItem.toJson()]},
      });
    });

    test('round-trips through fromJson(toJson())', () {
      final original = PostureResults(
        frontal: PostureViewResult(results: [frontalItem]),
        sagittal: PostureViewResult(results: [sagittalItem]),
      );
      final parsed = PostureResults.fromJson(original.toJson());
      expect(parsed.isComplete, isTrue);
      expect(parsed.frontal!.results.single.label, 'Shoulder tilt');
      expect(parsed.sagittal!.results.single.label, 'Forward head');
    });
  });

  group('One view only — valid, but incomplete (never fabricated)', () {
    test('frontal-only is not complete, and toJson omits sagittal entirely', () {
      final r = PostureResults(frontal: PostureViewResult(results: [frontalItem]));
      expect(r.isComplete, isFalse);
      expect(r.sagittal, isNull);
      expect(r.toJson().containsKey('sagittal'), isFalse);
    });

    test('sagittal-only is not complete, and toJson omits frontal entirely', () {
      final r = PostureResults(sagittal: PostureViewResult(results: [sagittalItem]));
      expect(r.isComplete, isFalse);
      expect(r.frontal, isNull);
      expect(r.toJson().containsKey('frontal'), isFalse);
    });
  });

  group('Neither view — rejected (never an empty assessment)', () {
    test('constructing with both null throws', () {
      expect(() => PostureResults(), throwsA(isA<MotionLabParseException>()));
    });

    test('parsing {} throws', () {
      expect(() => PostureResults.fromJson({}), throwsA(isA<MotionLabParseException>()));
    });
  });

  group('Legacy single-mode shape — backward compatible, never fabricates the other view', () {
    test('a legacy {mode: "frontal", results: [...]} record parses to frontal-only', () {
      final r = PostureResults.fromJson({
        'mode': 'frontal',
        'results': [frontalItem.toJson()],
      });
      expect(r.frontal!.results.single.label, 'Shoulder tilt');
      expect(r.sagittal, isNull);
      expect(r.isComplete, isFalse, reason: 'a single migrated/legacy view is still incomplete');
    });

    test('a legacy {mode: "sagittal", results: [...]} record parses to sagittal-only', () {
      final r = PostureResults.fromJson({
        'mode': 'sagittal',
        'results': [sagittalItem.toJson()],
      });
      expect(r.sagittal!.results.single.label, 'Forward head');
      expect(r.frontal, isNull);
    });

    test('an unknown legacy mode value throws rather than silently accepting it', () {
      expect(
        () => PostureResults.fromJson({'mode': 'oblique', 'results': []}),
        throwsA(isA<MotionLabParseException>()),
      );
    });

    test('re-serializing a legacy-parsed record now produces the current shape', () {
      final r = PostureResults.fromJson({'mode': 'frontal', 'results': [frontalItem.toJson()]});
      expect(r.toJson(), {'frontal': {'results': [frontalItem.toJson()]}});
    });
  });

  group('Malformed input', () {
    test('a non-list "results" in a view throws', () {
      expect(
        () => PostureViewResult.fromJson({'results': 'not-a-list'}),
        throwsA(isA<MotionLabParseException>()),
      );
    });

    test('a malformed measurement item throws', () {
      expect(
        () => PostureResultItem.fromJson({'label': 'x', 'value': 1, 'detail': 'y'}),
        throwsA(isA<MotionLabParseException>()),
      );
    });
  });
}
