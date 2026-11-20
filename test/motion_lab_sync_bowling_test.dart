// Verification for Stage 1 (Step 19C.4C-B) — Bowling Analysis save/retry
// integration. Mirrors test/motion_lab_sync_test.dart and
// test/motion_lab_sync_running_test.dart exactly, since Bowling reuses the
// same MotionLabSyncService/LocalLogStore pattern.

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

const _athlete = 'athlete-bowling-sync-test';

BowlingResults sampleBowling() => BowlingResults(
      type: 'fast', trunkLean: 12.0, armArc: 165.0, frontKnee: 174.0,
      headPosition: 0.8, bodyTilt: 5.5,
    );

Map<String, dynamic> savedAssessmentJson(String idempotencyKey, {String id = 'server-bowl-1'}) => {
      '_id': id,
      'athlete': _athlete,
      'tool': 'bowling',
      'assessedAt': '2026-11-18T12:10:00.000Z',
      'results': {
        'type': 'fast', 'trunkLean': 12.0, 'armArc': 165.0, 'frontKnee': 174.0,
        'headPosition': 0.8, 'bodyTilt': 5.5,
      },
      'idempotencyKey': idempotencyKey,
    };

Future<String> seedLocalEntry() async {
  final key = MotionLabSyncService.newIdempotencyKey();
  await LocalLogStore.addBowlingEntry({
    'date': '2026-11-18T12:10:00.000Z',
    'type': 'fast', 'trunkLean': 12.0, 'armArc': 165.0, 'frontKnee': 174.0,
    'headPosition': 0.8, 'bodyTilt': 5.5,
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

  group('Stable idempotency and successful save', () {
    test('an idempotency key is reused across retries and a successful upload persists the server id', () async {
      final key = await seedLocalEntry();
      String? sentKey;
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadBowling(
          idempotencyKey: key, assessedAt: DateTime.parse('2026-11-18T12:10:00.000Z'), results: sampleBowling()),
        (req) async {
          sentKey = (jsonDecode(req.body) as Map)['idempotencyKey'] as String;
          return jsonResponse(savedAssessmentJson(key), 201);
        },
      );
      expect(sentKey, key);
      expect(result.outcome, MotionLabUploadOutcome.synced);
      expect(result.serverId, 'server-bowl-1');

      final history = await LocalLogStore.bowlingHistory();
      final entry = history.firstWhere((e) => e['idempotencyKey'] == key);
      expect(entry['syncStatus'], 'synced');
      expect(entry['serverId'], 'server-bowl-1');
      expect(entry['armArc'], 165.0, reason: 'the original measurement is untouched by the sync update');
    });
  });

  group('Network failure, retry, offline preservation', () {
    test('a network failure leaves the entry pending, preserved, and retry reuses the same key', () async {
      final key = await seedLocalEntry();

      final failed = await withMockHttp(
        () => MotionLabSyncService.uploadBowling(
          idempotencyKey: key, assessedAt: DateTime.parse('2026-11-18T12:10:00.000Z'), results: sampleBowling()),
        (req) async => throw Exception('Connection refused'),
      );
      expect(failed.outcome, MotionLabUploadOutcome.pendingRetryable);
      final afterFailure = await LocalLogStore.bowlingHistory();
      expect(afterFailure.length, 1);
      expect(afterFailure.single['syncStatus'], 'pending');

      String? sentKey;
      final retried = await withMockHttp(
        () => MotionLabSyncService.uploadBowling(
          idempotencyKey: key, assessedAt: DateTime.parse('2026-11-18T12:10:00.000Z'), results: sampleBowling()),
        (req) async {
          sentKey = (jsonDecode(req.body) as Map)['idempotencyKey'] as String;
          return jsonResponse(savedAssessmentJson(key), 201);
        },
      );
      expect(sentKey, key);
      expect(retried.outcome, MotionLabUploadOutcome.synced);
      expect((await LocalLogStore.bowlingHistory()).length, 1,
          reason: 'the retry updates the existing entry, not a new one');
    });

    test('a timeout (504) is treated as recoverable', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadBowling(
          idempotencyKey: key, assessedAt: DateTime.now(), results: sampleBowling()),
        (req) async => http.Response('Gateway Timeout', 504),
      );
      expect(result.outcome, MotionLabUploadOutcome.pendingRetryable);
    });
  });

  group('Authentication failure', () {
    test('a 401 is recoverable, not a permanent rejection', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadBowling(
          idempotencyKey: key, assessedAt: DateTime.now(), results: sampleBowling()),
        (req) async => jsonResponse({'error': 'Invalid or expired token'}, 401),
      );
      expect(result.outcome, MotionLabUploadOutcome.pendingRetryable);
    });
  });

  group('Cooldown rejection', () {
    test('a 403 COOLDOWN_ACTIVE is permanent, with the next-available date surfaced', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadBowling(
          idempotencyKey: key, assessedAt: DateTime.now(), results: sampleBowling()),
        (req) async => jsonResponse({
              'error': 'This tool is on cooldown',
              'reasonCode': 'COOLDOWN_ACTIVE',
              'nextAvailableAt': '2026-12-02T12:00:00.000Z',
            }, 403),
      );
      expect(result.outcome, MotionLabUploadOutcome.rejected);
      expect(result.nextAvailableAt, DateTime.parse('2026-12-02T12:00:00.000Z'));
      final history = await LocalLogStore.bowlingHistory();
      expect(history.single['syncStatus'], 'rejected');
      expect(history.single['rejectReason'], 'COOLDOWN_ACTIVE');
    });
  });

  group('Subscription denial', () {
    test('a 403 SUBSCRIPTION_REQUIRED is a permanent rejection', () async {
      final key = await seedLocalEntry();
      final result = await withMockHttp(
        () => MotionLabSyncService.uploadBowling(
          idempotencyKey: key, assessedAt: DateTime.now(), results: sampleBowling()),
        (req) async => jsonResponse({'error': 'Not eligible', 'reasonCode': 'SUBSCRIPTION_REQUIRED'}, 403),
      );
      expect(result.outcome, MotionLabUploadOutcome.rejected);
    });
  });

  group('Cross-account isolation', () {
    test('one account\'s pending/synced bowling entries are never visible to another', () async {
      final key = await seedLocalEntry();
      LocalLogStore.setCurrentAccount('a-different-athlete');
      expect(await LocalLogStore.bowlingHistory(), isEmpty);
      expect(await LocalLogStore.unsyncedBowlingEntries(), isEmpty);
      LocalLogStore.setCurrentAccount(_athlete);
      expect((await LocalLogStore.unsyncedBowlingEntries()).single['idempotencyKey'], key);
    });
  });

  group('Recovery after restart', () {
    test('unsyncedBowlingEntries() finds a pending entry after re-reading persisted storage', () async {
      final key = await seedLocalEntry();
      final pending = await LocalLogStore.unsyncedBowlingEntries();
      expect(pending.length, 1);
      expect(pending.single['idempotencyKey'], key);
    });

    test('a synced entry is no longer offered as a retry candidate', () async {
      final key = await seedLocalEntry();
      await LocalLogStore.updateBowlingEntrySyncStatus(
        idempotencyKey: key, syncStatus: 'synced', serverId: 'server-bowl-9');
      expect(await LocalLogStore.unsyncedBowlingEntries(), isEmpty);
    });
  });

  group('No biomechanics calculation changes', () {
    test('BowlingResults never fabricates framesAnalyzed or any other unsupported field', () {
      // The real backend validator (utils/motionLab.js) rejects an
      // unexpected field — BowlingResults.toJson() must emit exactly the
      // 6 fields the backend accepts, nothing from the in-memory
      // _BowlingMetrics class's extra framesAnalyzed field.
      final json = sampleBowling().toJson();
      expect(json.keys.toSet(), {'type', 'trunkLean', 'armArc', 'frontKnee', 'headPosition', 'bodyTilt'});
    });
  });
}
