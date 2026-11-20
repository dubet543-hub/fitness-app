// Verification for Step 19C.4C — the Running Analysis save/retry
// integration (MotionLabSyncService.uploadRunning + its LocalLogStore
// sync-status bookkeeping). Mirrors test/motion_lab_sync_test.dart's
// Posture coverage exactly, since this reuses the same
// MotionLabSyncService/LocalLogStore pattern. Items 1-2 (serialization,
// API payload shape) are already covered for RunningResults by
// test/motion_lab_api_service_test.dart; cross-account isolation of
// LocalLogStore itself by test/local_log_store_account_isolation_test.dart.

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

const _athlete = 'athlete-running-sync-test';

RunningResults sampleRunning() => const RunningResults(
      trunkLean: 8.2, kneeDrive: 61.0, hipDrop: 3.1, armSwing: 42.5,
      headPosition: 1.2, footStrike: 'left', cadence: 172.0, overallScore: 78.5,
    );

Map<String, dynamic> savedAssessmentJson(String idempotencyKey, {String id = 'server-run-1'}) => {
      '_id': id,
      'athlete': _athlete,
      'tool': 'running',
      'assessedAt': '2026-11-18T12:05:00.000Z',
      'results': {
        'trunkLean': 8.2, 'kneeDrive': 61.0, 'hipDrop': 3.1, 'armSwing': 42.5,
        'headPosition': 1.2, 'footStrike': 'left', 'cadence': 172.0, 'overallScore': 78.5,
      },
      'idempotencyKey': idempotencyKey,
    };

Future<String> seedLocalEntry() async {
  final key = MotionLabSyncService.newIdempotencyKey();
  await LocalLogStore.addRunningEntry({
    'date': '2026-11-18T12:05:00.000Z',
    'trunkLean': 8.2, 'kneeDrive': 61.0, 'hipDrop': 3.1, 'armSwing': 42.5,
    'headPosition': 1.2, 'footStrike': 'left', 'cadence': 172.0, 'overallScore': 78.5,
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

  group('Stable idempotency key (item 3)', () {
    test('a key generated at save time is reused verbatim on retry', () async {
      final key = await seedLocalEntry();
      String? sentKey;
      await withMockHttp(
        () => MotionLabSyncService.uploadRunning(
          idempotencyKey: key, assessedAt: DateTime.parse('2026-11-18T12:05:00.000Z'), results: sampleRunning()),
        (req) async {
          sentKey = (jsonDecode(req.body) as Map)['idempotencyKey'] as String;
          return jsonResponse(savedAssessmentJson(key), 201);
        },
      );
      expect(sentKey, key);
    });
  });

  group('Successful save + server id persistence (items 4, 5)', () {
    test('a successful upload marks the local entry synced with the real server id', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadRunning(
          idempotencyKey: key, assessedAt: DateTime.parse('2026-11-18T12:05:00.000Z'), results: sampleRunning()),
        (req) async => jsonResponse(savedAssessmentJson(key), 201),
      );
      expect(result.outcome, MotionLabUploadOutcome.synced);
      expect(result.serverId, 'server-run-1');

      final history = await LocalLogStore.runningHistory();
      final entry = history.firstWhere((e) => e['idempotencyKey'] == key);
      expect(entry['syncStatus'], 'synced');
      expect(entry['serverId'], 'server-run-1');
      // The original measurement fields are untouched by the sync status
      // update — proof the upload path never rewrites the analysis output.
      expect(entry['kneeDrive'], 61.0);
    });
  });

  group('Network failure and retry without duplication (items 6, 7, 8)', () {
    test('a network failure leaves the entry pending, preserved, and retry reuses the same key', () async {
      final key = await seedLocalEntry();

      final failed = await withMockHttp(
        () => MotionLabSyncService.uploadRunning(
          idempotencyKey: key, assessedAt: DateTime.parse('2026-11-18T12:05:00.000Z'), results: sampleRunning()),
        (req) async => throw Exception('Connection refused'),
      );
      expect(failed.outcome, MotionLabUploadOutcome.pendingRetryable);
      final afterFailure = await LocalLogStore.runningHistory();
      expect(afterFailure.length, 1, reason: 'the completed result is never discarded');
      expect(afterFailure.single['syncStatus'], 'pending');

      String? sentKey;
      final retried = await withMockHttp(
        () => MotionLabSyncService.uploadRunning(
          idempotencyKey: key, assessedAt: DateTime.parse('2026-11-18T12:05:00.000Z'), results: sampleRunning()),
        (req) async {
          sentKey = (jsonDecode(req.body) as Map)['idempotencyKey'] as String;
          return jsonResponse(savedAssessmentJson(key), 201);
        },
      );
      expect(sentKey, key);
      expect(retried.outcome, MotionLabUploadOutcome.synced);
      final history = await LocalLogStore.runningHistory();
      expect(history.length, 1, reason: 'the retry must update the existing entry, not create a second one');
    });

    test('a timeout (504) is treated as recoverable', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadRunning(
          idempotencyKey: key, assessedAt: DateTime.now(), results: sampleRunning()),
        (req) async => http.Response('Gateway Timeout', 504),
      );
      expect(result.outcome, MotionLabUploadOutcome.pendingRetryable);
    });
  });

  group('Authentication expiry (item 9)', () {
    test('a 401 is recoverable, not a permanent rejection', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadRunning(
          idempotencyKey: key, assessedAt: DateTime.now(), results: sampleRunning()),
        (req) async => jsonResponse({'error': 'Invalid or expired token'}, 401),
      );
      expect(result.outcome, MotionLabUploadOutcome.pendingRetryable);
    });
  });

  group('Cooldown rejection (item 10)', () {
    test('a 403 COOLDOWN_ACTIVE is permanent, with the next-available date surfaced', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadRunning(
          idempotencyKey: key, assessedAt: DateTime.now(), results: sampleRunning()),
        (req) async => jsonResponse({
              'error': 'This tool is on cooldown',
              'reasonCode': 'COOLDOWN_ACTIVE',
              'nextAvailableAt': '2026-12-02T12:00:00.000Z',
            }, 403),
      );
      expect(result.outcome, MotionLabUploadOutcome.rejected);
      expect(result.nextAvailableAt, DateTime.parse('2026-12-02T12:00:00.000Z'));
      final history = await LocalLogStore.runningHistory();
      expect(history.single['syncStatus'], 'rejected');
      expect(history.single['rejectReason'], 'COOLDOWN_ACTIVE');
    });
  });

  group('Subscription denial (item 11)', () {
    test('a 403 SUBSCRIPTION_REQUIRED is a permanent rejection', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadRunning(
          idempotencyKey: key, assessedAt: DateTime.now(), results: sampleRunning()),
        (req) async => jsonResponse({'error': 'Not eligible', 'reasonCode': 'SUBSCRIPTION_REQUIRED'}, 403),
      );
      expect(result.outcome, MotionLabUploadOutcome.rejected);
      final history = await LocalLogStore.runningHistory();
      expect(history.single['syncStatus'], 'rejected');
      expect(history.single['rejectReason'], 'SUBSCRIPTION_REQUIRED');
    });
  });

  group('Cross-account isolation (item 12)', () {
    test('one account\'s pending/synced running entries are never visible to another', () async {
      final key = await seedLocalEntry();
      LocalLogStore.setCurrentAccount('a-different-athlete');
      expect(await LocalLogStore.runningHistory(), isEmpty);
      expect(await LocalLogStore.unsyncedRunningEntries(), isEmpty);
      LocalLogStore.setCurrentAccount(_athlete);
      expect((await LocalLogStore.unsyncedRunningEntries()).single['idempotencyKey'], key);
    });
  });

  group('Pending record recovery after app restart (item 13)', () {
    test('unsyncedRunningEntries() finds a pending entry after re-reading persisted storage', () async {
      final key = await seedLocalEntry();
      final pending = await LocalLogStore.unsyncedRunningEntries();
      expect(pending.length, 1);
      expect(pending.single['idempotencyKey'], key);
    });

    test('a synced entry is no longer offered as a retry candidate', () async {
      final key = await seedLocalEntry();
      await LocalLogStore.updateRunningEntrySyncStatus(
        idempotencyKey: key, syncStatus: 'synced', serverId: 'server-run-9');
      expect(await LocalLogStore.unsyncedRunningEntries(), isEmpty);
    });
  });

  group('Legacy history preservation (item 14)', () {
    test('a legacy unscoped running entry is preserved and still hidden from the scoped read path', () async {
      SharedPreferences.setMockInitialValues({
        'sc_token': 'test-jwt',
        'running_history_json': '[{"date":"2026-01-01T00:00:00.000Z","trunkLean":9.0,"kneeDrive":60.0,'
            '"hipDrop":3.0,"armSwing":40.0,"headPosition":1.0,"footStrike":"left","cadence":170.0,"overallScore":80.0}]',
      });
      LocalLogStore.setCurrentAccount(_athlete);
      expect((await LocalLogStore.legacyUnscopedRunningHistory()).length, 1);
      expect(await LocalLogStore.runningHistory(), isEmpty);
    });
  });
}
