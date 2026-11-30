// Verification for Step 19C.4A — the Flutter Motion Lab API client
// (ApiService's fetchMotionLabEligibility/createMotionLabAssessment/
// fetchMotionLabHistory) and its typed models. No real network call is
// made: `http.runWithClient` runs each test body in a Zone where the
// top-level `http.get`/`http.post` calls ApiService already uses resolve to
// a `MockClient`, so this needs no changes to ApiService's own networking
// (it still uses the same package:http calls everywhere else in the app).
//
// ApiService reads the auth token via SharedPreferences, so each test seeds
// `sc_token` the same way the rest of the app's own persisted-session code
// does.

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/api_service.dart';
import 'package:fitness_app/models/motion_lab_models.dart';
import 'package:fitness_app/services/secure_token_store.dart';

/// Runs [body] with every `package:http` top-level call (what ApiService
/// uses throughout) answered by [handler] instead of a real socket.
Future<T> withMockHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request) handler,
) {
  return http.runWithClient(body, () => MockClient(handler));
}

Future<void> signIn() async {
  SharedPreferences.setMockInitialValues({'sc_token': 'test-jwt-token'});
}

http.Response jsonResponse(Object body, int status) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

Map<String, dynamic> postureAssessmentJson({
  String id = 'a1',
  String athlete = 'athlete-1',
  String idempotencyKey = 'key-1',
}) => {
      '_id': id,
      'athlete': athlete,
      'tool': 'posture',
      'assessedAt': '2026-11-18T12:00:00.000Z',
      'results': {
        'frontal': {
          'results': [
            {'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'Within normal range'},
          ],
        },
      },
      'idempotencyKey': idempotencyKey,
      'createdAt': '2026-11-18T12:00:01.000Z',
      'updatedAt': '2026-11-18T12:00:01.000Z',
    };

Map<String, dynamic> runningAssessmentJson({String idempotencyKey = 'run-1'}) => {
      '_id': 'a2',
      'athlete': 'athlete-1',
      'tool': 'running',
      'assessedAt': '2026-11-18T12:05:00.000Z',
      'results': {
        'trunkLean': 8.2,
        'kneeDrive': 61.0,
        'hipDrop': 3.1,
        'armSwing': 42.5,
        'headPosition': 1.2,
        'footStrike': 'left',
        'cadence': 172.0,
        'overallScore': 78.5,
      },
      'idempotencyKey': idempotencyKey,
    };

Map<String, dynamic> bowlingAssessmentJson({String idempotencyKey = 'bowl-1'}) => {
      '_id': 'a3',
      'athlete': 'athlete-1',
      'tool': 'bowling',
      'assessedAt': '2026-11-18T12:10:00.000Z',
      'results': {
        'type': 'fast',
        'trunkLean': 12.0,
        'armArc': 165.0,
        'frontKnee': 174.0,
        'headPosition': 0.8,
        'bodyTilt': 5.5,
      },
      'idempotencyKey': idempotencyKey,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Step 19C.7: the token now lives in platform-secure storage, which
  // migrates in whatever SharedPreferences has on first read. Without a
  // fresh fake per test, a token migrated by an EARLIER test (e.g. via
  // signIn()) would persist in the shared fake and leak into a LATER
  // test that resets SharedPreferences expecting a clean "no token" state.
  setUp(() {
    SecureTokenStore.store = FakeSecureStore();
  });

  group('Assessment response parsing', () {
    test('a posture assessment response parses into typed fields', () async {
      await signIn();
      await withMockHttp(() async {
        final a = await ApiService.createMotionLabAssessment(
          tool: MotionLabTool.posture,
          assessedAt: DateTime.utc(2026, 11, 18, 12),
          results: PostureResults(frontal: const PostureViewResult(results: [
            PostureResultItem(label: 'Shoulder tilt', value: '2.1°', detail: 'Within normal range'),
          ])),
          idempotencyKey: 'key-1',
        );
        expect(a.id, 'a1');
        expect(a.tool, MotionLabTool.posture);
        expect(a.assessedAt, DateTime.parse('2026-11-18T12:00:00.000Z'));
        final results = a.results as PostureResults;
        expect(results.frontal!.results.single.label, 'Shoulder tilt');
        expect(results.sagittal, isNull);
      }, (req) async => jsonResponse(postureAssessmentJson(), 201));
    });

    test('a running assessment response parses the exact persisted field names', () async {
      await signIn();
      await withMockHttp(() async {
        final a = await ApiService.createMotionLabAssessment(
          tool: MotionLabTool.running,
          assessedAt: DateTime.utc(2026, 11, 18, 12, 5),
          results: const RunningResults(
            trunkLean: 8.2, kneeDrive: 61.0, hipDrop: 3.1, armSwing: 42.5,
            headPosition: 1.2, footStrike: 'left', cadence: 172.0, overallScore: 78.5,
          ),
          idempotencyKey: 'run-1',
        );
        final r = a.results as RunningResults;
        // Deliberately checking the field is named kneeDrive, not kneeDriver
        // (the in-memory RunningMetrics class's field name) — this is what
        // the backend actually persists and returns.
        expect(r.kneeDrive, 61.0);
        expect(r.footStrike, 'left');
      }, (req) async => jsonResponse(runningAssessmentJson(), 201));
    });

    test('a bowling assessment response parses correctly', () async {
      await signIn();
      await withMockHttp(() async {
        final a = await ApiService.createMotionLabAssessment(
          tool: MotionLabTool.bowling,
          assessedAt: DateTime.utc(2026, 11, 18, 12, 10),
          results: BowlingResults(
            type: 'fast', trunkLean: 12.0, armArc: 165.0, frontKnee: 174.0,
            headPosition: 0.8, bodyTilt: 5.5,
          ),
          idempotencyKey: 'bowl-1',
        );
        final r = a.results as BowlingResults;
        expect(r.type, 'fast');
        expect(r.armArc, 165.0);
      }, (req) async => jsonResponse(bowlingAssessmentJson(), 201));
    });

    test('a malformed assessment response is a MotionLabApiException, not a crash', () async {
      await signIn();
      await withMockHttp(() async {
        expect(
          () => ApiService.createMotionLabAssessment(
            tool: MotionLabTool.posture,
            assessedAt: DateTime.now(),
            results: const RunningResults(
              trunkLean: 1, kneeDrive: 1, hipDrop: 1, armSwing: 1,
              headPosition: 1, footStrike: 'left', cadence: 1, overallScore: 1,
            ),
            idempotencyKey: 'bad-1',
          ),
          throwsA(isA<MotionLabApiException>()
              .having((e) => e.kind, 'kind', MotionLabErrorKind.serverError)),
        );
      }, (req) async => jsonResponse({
            '_id': 'bad', 'athlete': 'a', 'tool': 'posture',
            'assessedAt': '2026-01-01T00:00:00.000Z',
            // Missing the required "results"/"mode" fields for posture.
            'results': {'mode': 'frontal'},
            'idempotencyKey': 'bad-1',
          }, 201));
    });
  });

  group('Eligibility response parsing', () {
    test('an eligible response parses with no nextAvailableAt', () async {
      await signIn();
      await withMockHttp(() async {
        final e = await ApiService.fetchMotionLabEligibility(MotionLabTool.posture);
        expect(e.eligible, true);
        expect(e.reasonCode, MotionLabReasonCode.ok);
        expect(e.nextAvailableAt, isNull);
      }, (req) async => jsonResponse({
            'tool': 'posture', 'eligible': true, 'reasonCode': 'OK', 'nextAvailableAt': null,
          }, 200));
    });

    test('an unrecognised reason code falls back to unknown, not a crash', () async {
      await signIn();
      await withMockHttp(() async {
        final e = await ApiService.fetchMotionLabEligibility(MotionLabTool.posture);
        expect(e.reasonCode, MotionLabReasonCode.unknown);
      }, (req) async => jsonResponse({
            'tool': 'posture', 'eligible': false, 'reasonCode': 'SOMETHING_NEW',
          }, 200));
    });
  });

  group('Authenticated requests', () {
    test('every Motion Lab request carries the stored bearer token', () async {
      await signIn();
      String? seenAuth;
      await withMockHttp(() async {
        await ApiService.fetchMotionLabEligibility(MotionLabTool.posture);
      }, (req) async {
        seenAuth = req.headers['Authorization'];
        return jsonResponse({'tool': 'posture', 'eligible': true, 'reasonCode': 'OK'}, 200);
      });
      expect(seenAuth, 'Bearer test-jwt-token');
    });

    test('a request with no stored token omits the Authorization header', () async {
      SharedPreferences.setMockInitialValues({});
      String? seenAuth = 'unset';
      bool sawHeader = false;
      await withMockHttp(() async {
        try {
          await ApiService.fetchMotionLabEligibility(MotionLabTool.posture);
        } catch (_) {}
      }, (req) async {
        sawHeader = req.headers.containsKey('Authorization');
        seenAuth = req.headers['Authorization'];
        return jsonResponse({'error': 'No token provided'}, 401);
      });
      expect(sawHeader, false, reason: 'seenAuth=$seenAuth');
    });
  });

  group('Invalid tool', () {
    test('an unrecognised tool in an eligibility response is a parse failure', () async {
      await signIn();
      await withMockHttp(() async {
        expect(
          () => ApiService.fetchMotionLabEligibility(MotionLabTool.posture),
          throwsA(isA<MotionLabApiException>()),
        );
      }, (req) async => jsonResponse({'tool': 'yoga', 'eligible': false, 'reasonCode': 'UNSUPPORTED_TOOL'}, 200));
    });

    test('the server-side 400 for an unsupported tool maps to invalidRequest', () async {
      await signIn();
      await withMockHttp(() async {
        await expectLater(
          ApiService.fetchMotionLabEligibility(MotionLabTool.posture),
          throwsA(isA<MotionLabApiException>()
              .having((e) => e.kind, 'kind', MotionLabErrorKind.invalidRequest)),
        );
      }, (req) async => jsonResponse({'error': 'Unsupported tool type'}, 400));
    });
  });

  group('Cooldown denial', () {
    test('a 403 COOLDOWN_ACTIVE response carries the reason and next-available date', () async {
      await signIn();
      await withMockHttp(() async {
        await expectLater(
          ApiService.createMotionLabAssessment(
            tool: MotionLabTool.posture,
            assessedAt: DateTime.now(),
            results: PostureResults(frontal: const PostureViewResult(results: [
              PostureResultItem(label: 'x', value: '1', detail: 'y'),
            ])),
            idempotencyKey: 'blocked-1',
          ),
          throwsA(isA<MotionLabApiException>()
              .having((e) => e.kind, 'kind', MotionLabErrorKind.cooldownActive)
              .having((e) => e.reasonCode, 'reasonCode', 'COOLDOWN_ACTIVE')
              .having((e) => e.nextAvailableAt, 'nextAvailableAt', DateTime.parse('2026-12-02T12:00:00.000Z'))),
        );
      }, (req) async => jsonResponse({
            'error': 'This tool is on cooldown',
            'reasonCode': 'COOLDOWN_ACTIVE',
            'nextAvailableAt': '2026-12-02T12:00:00.000Z',
          }, 403));
    });
  });

  group('Unavailable backend', () {
    test('a dropped connection surfaces as a network MotionLabApiException', () async {
      await signIn();
      await withMockHttp(() async {
        await expectLater(
          ApiService.fetchMotionLabEligibility(MotionLabTool.posture),
          throwsA(isA<MotionLabApiException>()
              .having((e) => e.kind, 'kind', MotionLabErrorKind.network)),
        );
      }, (req) async => throw const SocketExceptionStub());
    });

    test('a 404 (route not deployed yet) surfaces as notFound, never as "eligible"', () async {
      await signIn();
      await withMockHttp(() async {
        await expectLater(
          ApiService.fetchMotionLabEligibility(MotionLabTool.posture),
          throwsA(isA<MotionLabApiException>()
              .having((e) => e.kind, 'kind', MotionLabErrorKind.notFound)),
        );
      }, (req) async => http.Response(
            '<!doctype html><html><body>Not found</body></html>', 404,
            headers: {'content-type': 'text/html'}));
    });

    test('a 503 surfaces as serverError, not a crash', () async {
      await signIn();
      await withMockHttp(() async {
        await expectLater(
          ApiService.fetchMotionLabEligibility(MotionLabTool.posture),
          throwsA(isA<MotionLabApiException>()
              .having((e) => e.kind, 'kind', MotionLabErrorKind.serverError)),
        );
      }, (req) async => http.Response('Service Unavailable', 503));
    });
  });

  group('Expired authentication', () {
    test('a 401 response maps to unauthenticated', () async {
      await signIn();
      await withMockHttp(() async {
        await expectLater(
          ApiService.fetchMotionLabEligibility(MotionLabTool.posture),
          throwsA(isA<MotionLabApiException>()
              .having((e) => e.kind, 'kind', MotionLabErrorKind.unauthenticated)),
        );
      }, (req) async => jsonResponse({'error': 'Invalid or expired token'}, 401));
    });
  });

  group('Exact idempotent retry', () {
    test('a 200 (existing record returned, not re-created) parses the same as a 201', () async {
      await signIn();
      await withMockHttp(() async {
        final a = await ApiService.createMotionLabAssessment(
          tool: MotionLabTool.posture,
          assessedAt: DateTime.utc(2026, 11, 18, 12),
          results: PostureResults(frontal: const PostureViewResult(results: [
            PostureResultItem(label: 'Shoulder tilt', value: '2.1°', detail: 'Within normal range'),
          ])),
          idempotencyKey: 'retry-1',
        );
        expect(a.id, 'a1');
      }, (req) async => jsonResponse(postureAssessmentJson(idempotencyKey: 'retry-1'), 200));
    });
  });

  group('Conflicting idempotency key', () {
    test('a 409 response maps to conflict', () async {
      await signIn();
      await withMockHttp(() async {
        await expectLater(
          ApiService.createMotionLabAssessment(
            tool: MotionLabTool.posture,
            assessedAt: DateTime.now(),
            results: PostureResults(frontal: const PostureViewResult(results: [
              PostureResultItem(label: 'x', value: '1', detail: 'y'),
            ])),
            idempotencyKey: 'reused-1',
          ),
          throwsA(isA<MotionLabApiException>()
              .having((e) => e.kind, 'kind', MotionLabErrorKind.conflict)),
        );
      }, (req) async => jsonResponse(
            {'error': 'This idempotency key was already used for a different assessment'}, 409));
    });
  });

  group('Pagination and tool filtering', () {
    test('the tool filter and limit/skip are sent as query parameters', () async {
      await signIn();
      Uri? seenUri;
      await withMockHttp(() async {
        await ApiService.fetchMotionLabHistory(tool: MotionLabTool.bowling, limit: 10, skip: 20);
      }, (req) async {
        seenUri = req.url;
        return jsonResponse([], 200);
      });
      expect(seenUri!.queryParameters['tool'], 'bowling');
      expect(seenUri!.queryParameters['limit'], '10');
      expect(seenUri!.queryParameters['skip'], '20');
    });

    test('hasMore is true when a full page is returned', () async {
      await signIn();
      final page = await withMockHttp(
        () => ApiService.fetchMotionLabHistory(limit: 2),
        (req) async => jsonResponse([postureAssessmentJson(), runningAssessmentJson()], 200),
      );
      expect(page.items.length, 2);
      expect(page.hasMore, true);
    });

    test('hasMore is false on a short final page', () async {
      await signIn();
      final page = await withMockHttp(
        () => ApiService.fetchMotionLabHistory(limit: 50),
        (req) async => jsonResponse([postureAssessmentJson()], 200),
      );
      expect(page.items.length, 1);
      expect(page.hasMore, false);
    });

    test('mixed-tool history parses each assessment with its own result type', () async {
      await signIn();
      final page = await withMockHttp(
        () => ApiService.fetchMotionLabHistory(),
        (req) async => jsonResponse(
          [postureAssessmentJson(), runningAssessmentJson(), bowlingAssessmentJson()], 200),
      );
      expect(page.items[0].results, isA<PostureResults>());
      expect(page.items[1].results, isA<RunningResults>());
      expect(page.items[2].results, isA<BowlingResults>());
    });
  });
}

/// A minimal stand-in for a real socket-level failure (no connectivity),
/// without depending on dart:io's SocketException type signature directly.
class SocketExceptionStub implements Exception {
  const SocketExceptionStub();
  @override
  String toString() => 'SocketExceptionStub: Connection refused';
}
