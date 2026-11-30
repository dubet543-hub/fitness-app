// Verification for Step 19C.4B-1 — the Posture save/retry integration
// (MotionLabSyncService + its LocalLogStore sync-status bookkeeping).
// Items 1-3 (serialization, request shape, authenticated requests) are
// already covered end-to-end by test/motion_lab_api_service_test.dart;
// items 13-14 (cross-account isolation, legacy history preservation) by
// test/local_log_store_account_isolation_test.dart. This file covers what's
// new here: idempotency-key stability, the upload outcomes, and how a
// local history entry's sync status evolves through them.

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/services/local_log_store.dart';
import 'package:fitness_app/services/motion_lab_sync.dart';
import 'package:fitness_app/models/motion_lab_models.dart';
import 'package:fitness_app/services/secure_token_store.dart';

Future<T> withMockHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request) handler,
) {
  return http.runWithClient(body, () => MockClient(handler));
}

http.Response jsonResponse(Object body, int status) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

const _athlete = 'athlete-posture-sync-test';

PostureResults samplePosture() => PostureResults(frontal: const PostureViewResult(results: [
      PostureResultItem(label: 'Shoulder tilt', value: '2.1°', detail: 'Within normal range'),
    ]));

Map<String, dynamic> savedAssessmentJson(String idempotencyKey, {String id = 'server-1'}) => {
      '_id': id,
      'athlete': _athlete,
      'tool': 'posture',
      'assessedAt': '2026-11-18T12:00:00.000Z',
      'results': {
        'mode': 'frontal',
        'results': [
          {'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'Within normal range'},
        ],
      },
      'idempotencyKey': idempotencyKey,
    };

Future<String> seedLocalEntry() async {
  final key = MotionLabSyncService.newIdempotencyKey();
  await LocalLogStore.addPostureEntry({
    'date': '2026-11-18T12:00:00.000Z',
    'mode': 'frontal',
    'results': [
      {'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'Within normal range'},
    ],
    'idempotencyKey': key,
    'syncStatus': 'pending',
  });
  return key;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SecureTokenStore.store = FakeSecureStore();
    SharedPreferences.setMockInitialValues({'sc_token': 'test-jwt'});
    LocalLogStore.setCurrentAccount(_athlete);
  });

  group('Stable idempotency key (item 4)', () {
    test('keys are non-empty, within the backend length limit, and unique per call', () {
      final a = MotionLabSyncService.newIdempotencyKey();
      final b = MotionLabSyncService.newIdempotencyKey();
      expect(a, isNotEmpty);
      expect(a.length, lessThanOrEqualTo(128));
      expect(a, isNot(equals(b)), reason: 'each completed assessment gets its own key');
    });
  });

  group('Successful cloud save (items 5, 6, 17)', () {
    test('a successful upload is marked synced locally with the real server id', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key,
          assessedAt: DateTime.parse('2026-11-18T12:00:00.000Z'),
          results: samplePosture(),
        ),
        (req) async => jsonResponse(savedAssessmentJson(key), 201),
      );
      expect(result.outcome, MotionLabUploadOutcome.synced);
      expect(result.serverId, 'server-1');

      final history = await LocalLogStore.postureHistory();
      final entry = history.firstWhere((e) => e['idempotencyKey'] == key);
      expect(entry['syncStatus'], 'synced', reason: 'history refresh reflects the new sync status');
      expect(entry['serverId'], 'server-1');
    });
  });

  group('Network failure, retry, and preservation (items 7, 8, 9)', () {
    test('a network failure leaves the entry pending (never deleted), and a retry reuses the same key', () async {
      final key = await seedLocalEntry();

      final failed = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key,
          assessedAt: DateTime.parse('2026-11-18T12:00:00.000Z'),
          results: samplePosture(),
        ),
        (req) async => throw Exception('Connection refused'),
      );
      expect(failed.outcome, MotionLabUploadOutcome.pendingRetryable);

      final afterFailure = await LocalLogStore.postureHistory();
      expect(afterFailure.length, 1, reason: 'the completed result is never discarded after a failed upload');
      expect(afterFailure.single['syncStatus'], 'pending');

      String? sentKey;
      final retried = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key,
          assessedAt: DateTime.parse('2026-11-18T12:00:00.000Z'),
          results: samplePosture(),
        ),
        (req) async {
          sentKey = (jsonDecode(req.body) as Map)['idempotencyKey'] as String;
          return jsonResponse(savedAssessmentJson(key), 201);
        },
      );
      expect(sentKey, key, reason: 'retry must reuse the exact same idempotency key, not mint a new one');
      expect(retried.outcome, MotionLabUploadOutcome.synced);
    });

    test('a timeout-shaped failure (MotionLabApiException, network kind) is also pendingRetryable', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key,
          assessedAt: DateTime.now(),
          results: samplePosture(),
        ),
        (req) async => http.Response('Gateway Timeout', 504),
      );
      expect(result.outcome, MotionLabUploadOutcome.pendingRetryable);
      final history = await LocalLogStore.postureHistory();
      expect(history.single['syncStatus'], 'pending');
    });
  });

  group('Authentication expiration (item 10)', () {
    test('a 401 is recoverable, not a permanent rejection', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key, assessedAt: DateTime.now(), results: samplePosture()),
        (req) async => jsonResponse({'error': 'Invalid or expired token'}, 401),
      );
      expect(result.outcome, MotionLabUploadOutcome.pendingRetryable,
          reason: 're-signing in and retrying with the same key must still be possible');
      final history = await LocalLogStore.postureHistory();
      expect(history.single['syncStatus'], 'pending');
    });
  });

  group('Cooldown rejection (item 11)', () {
    test('a 403 COOLDOWN_ACTIVE is a permanent rejection, with the next-available date surfaced', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key, assessedAt: DateTime.now(), results: samplePosture()),
        (req) async => jsonResponse({
              'error': 'This tool is on cooldown',
              'reasonCode': 'COOLDOWN_ACTIVE',
              'nextAvailableAt': '2026-12-02T12:00:00.000Z',
            }, 403),
      );
      expect(result.outcome, MotionLabUploadOutcome.rejected);
      expect(result.nextAvailableAt, DateTime.parse('2026-12-02T12:00:00.000Z'));
      final history = await LocalLogStore.postureHistory();
      expect(history.single['syncStatus'], 'rejected');
      expect(history.single['rejectReason'], 'COOLDOWN_ACTIVE');
    });
  });

  group('Release-holdback denial (item 12)', () {
    test('a 403 RELEASE_HELD_BACK is a permanent rejection, not retried as a network issue', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key, assessedAt: DateTime.now(), results: samplePosture()),
        (req) async => jsonResponse({'error': 'Not eligible', 'reasonCode': 'RELEASE_HELD_BACK'}, 403),
      );
      expect(result.outcome, MotionLabUploadOutcome.rejected);
      final history = await LocalLogStore.postureHistory();
      expect(history.single['syncStatus'], 'rejected');
      expect(history.single['rejectReason'], 'RELEASE_HELD_BACK');
    });
  });

  group('Conflicting idempotency key reuse', () {
    test('a 409 (key reused for a different payload) is a permanent rejection', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key, assessedAt: DateTime.now(), results: samplePosture()),
        (req) async => jsonResponse({'error': 'Key already used for a different assessment'}, 409),
      );
      expect(result.outcome, MotionLabUploadOutcome.rejected);
    });

    test('an exact idempotent retry (200, same record) is treated identically to a 201 success', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadPosture(
          idempotencyKey: key, assessedAt: DateTime.parse('2026-11-18T12:00:00.000Z'), results: samplePosture()),
        (req) async => jsonResponse(savedAssessmentJson(key), 200),
      );
      expect(result.outcome, MotionLabUploadOutcome.synced);
      expect(result.serverId, 'server-1');
    });
  });

  group('App restart with a pending assessment (item 15)', () {
    test('unsyncedPostureEntries() finds a pending entry after re-reading persisted storage', () async {
      final key = await seedLocalEntry();
      // SharedPreferences.setMockInitialValues already models what's "on
      // disk" — re-querying through LocalLogStore with no in-memory
      // shortcuts is exactly what a fresh app launch does: read the
      // persisted JSON back and find the same still-pending entry.
      final pending = await LocalLogStore.unsyncedPostureEntries();
      expect(pending.length, 1);
      expect(pending.single['idempotencyKey'], key);
    });

    test('a synced or rejected entry is no longer offered as a retry candidate', () async {
      final key = await seedLocalEntry();
      await LocalLogStore.updatePostureEntrySyncStatus(
        idempotencyKey: key, syncStatus: 'synced', serverId: 'server-9');
      expect(await LocalLogStore.unsyncedPostureEntries(), isEmpty);
    });
  });

  group('Cross-account isolation of sync state', () {
    test('one account\'s pending entry is never visible to another account', () async {
      final key = await seedLocalEntry();
      LocalLogStore.setCurrentAccount('a-different-athlete');
      expect(await LocalLogStore.unsyncedPostureEntries(), isEmpty);
      LocalLogStore.setCurrentAccount(_athlete);
      expect((await LocalLogStore.unsyncedPostureEntries()).single['idempotencyKey'], key);
    });
  });
}
