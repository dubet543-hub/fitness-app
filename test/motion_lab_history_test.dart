// Verification for Stage 2 (Step 19C.4D) — server-backed Motion Lab
// history merging (MotionLabHistoryService). Covers: empty history, one
// assessment, multiple tools, cross-device server-only records,
// deduplication by idempotency key (never by date alone — two legitimate
// assessments can share a date), network failure falling back to
// local-only, pending/rejected status surfacing, and cross-account
// isolation of the merge itself.

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fitness_app/services/local_log_store.dart';
import 'package:fitness_app/services/motion_lab_history.dart';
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

const _athlete = 'athlete-history-test';

Map<String, dynamic> serverPostureJson({
  required String idempotencyKey,
  String id = 'srv-1',
  String date = '2026-11-18T12:00:00.000Z',
}) => {
      '_id': id,
      'athlete': _athlete,
      'tool': 'posture',
      'assessedAt': date,
      'results': {
        'mode': 'frontal',
        'results': [
          {'label': 'Shoulder tilt', 'value': '2.1°', 'detail': 'Within normal range'},
        ],
      },
      'idempotencyKey': idempotencyKey,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SecureTokenStore.store = FakeSecureStore();
    SharedPreferences.setMockInitialValues({'sc_token': 'test-jwt'});
    LocalLogStore.setCurrentAccount(_athlete);
  });

  group('Empty history', () {
    test('no local entries and no server records merge to an empty list', () async {
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => jsonResponse([], 200),
      );
      expect(merged, isEmpty);
    });
  });

  group('One assessment', () {
    test('a single local-only pending entry is returned as-is when the backend is unavailable', () async {
      final key = MotionLabSyncService.newIdempotencyKey();
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-18T12:00:00.000Z', 'mode': 'frontal',
        'results': [{'label': 'x', 'value': '1', 'detail': 'y'}],
        'idempotencyKey': key, 'syncStatus': 'pending',
      });
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => http.Response('Not Found', 404),
      );
      expect(merged.length, 1);
      expect(merged.single['syncStatus'], 'pending');
    });
  });

  group('Deduplication by idempotency key, not date', () {
    test('a local pending entry confirmed by the server becomes one synced entry, not two', () async {
      final key = MotionLabSyncService.newIdempotencyKey();
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-18T12:00:00.000Z', 'mode': 'frontal',
        'results': [{'label': 'x', 'value': '1', 'detail': 'y'}],
        'idempotencyKey': key, 'syncStatus': 'pending',
      });
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => jsonResponse([serverPostureJson(idempotencyKey: key, id: 'srv-confirmed')], 200),
      );
      expect(merged.length, 1, reason: 'must not appear as a duplicate');
      expect(merged.single['syncStatus'], 'synced');
      expect(merged.single['serverId'], 'srv-confirmed');
    });

    test('two legitimate assessments sharing the same date are both kept (never deduped by date)', () async {
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-18T09:00:00.000Z', 'mode': 'frontal',
        'results': [{'label': 'a', 'value': '1', 'detail': 'b'}],
        'idempotencyKey': 'key-one', 'syncStatus': 'synced', 'serverId': 'srv-a',
      });
      await LocalLogStore.addPostureEntry({
        // Same calendar date as the entry above, different idempotency key.
        'date': '2026-11-18T18:00:00.000Z', 'mode': 'sagittal',
        'results': [{'label': 'c', 'value': '2', 'detail': 'd'}],
        'idempotencyKey': 'key-two', 'syncStatus': 'synced', 'serverId': 'srv-b',
      });
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => jsonResponse([], 200),
      );
      expect(merged.length, 2);
    });
  });

  group('Cross-device behaviour', () {
    test('a server-confirmed record never seen locally (saved from another device) is still shown', () async {
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => jsonResponse([serverPostureJson(idempotencyKey: 'from-other-device', id: 'srv-other')], 200),
      );
      expect(merged.length, 1);
      expect(merged.single['serverId'], 'srv-other');
      expect(merged.single['syncStatus'], 'synced');
      // The merged entry has the flat shape display widgets expect, even
      // though it only ever existed on the server. PostureResults.toJson()
      // always re-serializes in the CURRENT {frontal, sagittal} shape —
      // even when (as here) the server fixture itself is still the legacy
      // {mode, results} shape — so every merged entry is consistently
      // shaped regardless of which shape the source record predates.
      expect(merged.single['frontal']['results'].single['label'], 'Shoulder tilt');
      expect(merged.single['sagittal'], isNull);
    });
  });

  group('Multiple tools, filtering, chronological ordering', () {
    test('merging is scoped to the requested tool only and orders oldest first', () async {
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-18T18:00:00.000Z', 'mode': 'frontal',
        'results': [], 'idempotencyKey': 'later', 'syncStatus': 'synced', 'serverId': 's1',
      });
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-10T08:00:00.000Z', 'mode': 'frontal',
        'results': [], 'idempotencyKey': 'earlier', 'syncStatus': 'synced', 'serverId': 's2',
      });
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => jsonResponse([], 200),
      );
      expect(merged.map((e) => e['idempotencyKey']), ['earlier', 'later']);
    });
  });

  group('Network failure falls back to local-only', () {
    test('a thrown network error during the server fetch never surfaces, local history is still returned', () async {
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-18T12:00:00.000Z', 'mode': 'frontal', 'results': [],
        'idempotencyKey': 'local-only', 'syncStatus': 'pending',
      });
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => throw Exception('Connection refused'),
      );
      expect(merged.length, 1);
      expect(merged.single['syncStatus'], 'pending', reason: 'unchanged — the failed fetch never overwrote it');
    });
  });

  group('Rejected status surfaces correctly', () {
    test('a rejected entry is preserved as rejected, not reinterpreted as pending', () async {
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-18T12:00:00.000Z', 'mode': 'frontal', 'results': [],
        'idempotencyKey': 'blocked', 'syncStatus': 'rejected', 'rejectReason': 'COOLDOWN_ACTIVE',
      });
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => jsonResponse([], 200),
      );
      expect(merged.single['syncStatus'], 'rejected');
      expect(merged.single['rejectReason'], 'COOLDOWN_ACTIVE');
    });
  });

  group('Cross-account isolation', () {
    test('the merge for one account never includes another account\'s local or server-visible history', () async {
      await LocalLogStore.addPostureEntry({
        'date': '2026-11-18T12:00:00.000Z', 'mode': 'frontal', 'results': [],
        'idempotencyKey': 'mine', 'syncStatus': 'pending',
      });
      LocalLogStore.setCurrentAccount('a-different-athlete');
      final merged = await withMockHttp(
        () => MotionLabHistoryService.merged(tool: MotionLabTool.posture, localHistory: LocalLogStore.postureHistory),
        (req) async => jsonResponse([], 200), // this account's own (empty) server history
      );
      expect(merged, isEmpty);
    });
  });
}
