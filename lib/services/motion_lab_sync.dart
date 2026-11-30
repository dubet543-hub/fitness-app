import 'dart:math';

import '../api_service.dart';
import '../models/motion_lab_models.dart';
import 'local_log_store.dart';

/// Shared Motion Lab upload logic — built for Posture first (Step 19C,
/// "Posture Analysis MongoDB Integration"), written so Running and Bowling
/// can reuse the same pattern once their own integration phases begin.
///
/// Policy: generate exactly one idempotency key per completed assessment,
/// persist it immediately (via LocalLogStore, before any network call), and
/// reuse that same key for every retry of that attempt — never a fresh key
/// per retry, and never retried automatically/indefinitely in the
/// background. A policy rejection (cooldown, subscription, release-
/// holdback, or a conflicting reuse of the key) is never treated as a
/// transient failure worth retrying with the same payload.
class MotionLabSyncService {
  MotionLabSyncService._();

  static final Random _rng = Random.secure();

  /// A new, locally-unique idempotency key. Not a cryptographic value and
  /// not required to be — the backend's uniqueness constraint is scoped to
  /// (athlete, key), so this only needs to not collide with this athlete's
  /// own other attempts, which an epoch-microsecond + random suffix easily
  /// satisfies without adding a UUID package dependency for one call site.
  static String newIdempotencyKey() {
    final ts = DateTime.now().microsecondsSinceEpoch;
    final rand = _rng.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return 'ml-$ts-$rand';
  }

  /// Attempts to upload a completed Posture assessment. Never throws —
  /// every outcome (including a network failure) is reported through
  /// [MotionLabUploadResult] so the caller can update the local entry's
  /// sync status and decide what to show, rather than this service
  /// guessing at UI behaviour.
  static Future<MotionLabUploadResult> uploadPosture({
    required String idempotencyKey,
    required DateTime assessedAt,
    required PostureResults results,
    String? algorithmVersion,
    String? thresholdVersion,
    Map<String, dynamic>? captureQuality,
  }) async {
    try {
      final saved = await ApiService.createMotionLabAssessment(
        tool: MotionLabTool.posture,
        assessedAt: assessedAt,
        results: results,
        idempotencyKey: idempotencyKey,
        algorithmVersion: algorithmVersion,
        thresholdVersion: thresholdVersion,
        captureQuality: captureQuality,
      );
      await LocalLogStore.updatePostureEntrySyncStatus(
        idempotencyKey: idempotencyKey,
        syncStatus: 'synced',
        serverId: saved.id,
      );
      return MotionLabUploadResult(outcome: MotionLabUploadOutcome.synced, serverId: saved.id);
    } on MotionLabApiException catch (e) {
      if (_isPermanentRejection(e.kind)) {
        await LocalLogStore.updatePostureEntrySyncStatus(
          idempotencyKey: idempotencyKey,
          syncStatus: 'rejected',
          rejectReason: e.reasonCode ?? e.kind.name,
        );
        return MotionLabUploadResult(
          outcome: MotionLabUploadOutcome.rejected,
          reasonCode: e.reasonCode,
          message: e.message,
          nextAvailableAt: e.nextAvailableAt,
        );
      }
      // Network/unreachable/unauthenticated/server error: left as 'pending'
      // — the exact same idempotency key is safe to retry once the
      // underlying problem (connectivity, an expired token the user has
      // since refreshed, a transient server issue) is gone.
      return MotionLabUploadResult(outcome: MotionLabUploadOutcome.pendingRetryable, message: e.message);
    } catch (_) {
      return MotionLabUploadResult(
        outcome: MotionLabUploadOutcome.pendingRetryable,
        message: 'Could not reach the server. Check your connection and try again.',
      );
    }
  }

  /// Attempts to upload a completed Running assessment. Same contract as
  /// [uploadPosture] — never throws, every outcome (including a network
  /// failure) comes back through [MotionLabUploadResult].
  static Future<MotionLabUploadResult> uploadRunning({
    required String idempotencyKey,
    required DateTime assessedAt,
    required RunningResults results,
    String? algorithmVersion,
    String? thresholdVersion,
    Map<String, dynamic>? captureQuality,
  }) async {
    try {
      final saved = await ApiService.createMotionLabAssessment(
        tool: MotionLabTool.running,
        assessedAt: assessedAt,
        results: results,
        idempotencyKey: idempotencyKey,
        algorithmVersion: algorithmVersion,
        thresholdVersion: thresholdVersion,
        captureQuality: captureQuality,
      );
      await LocalLogStore.updateRunningEntrySyncStatus(
        idempotencyKey: idempotencyKey,
        syncStatus: 'synced',
        serverId: saved.id,
      );
      return MotionLabUploadResult(outcome: MotionLabUploadOutcome.synced, serverId: saved.id);
    } on MotionLabApiException catch (e) {
      if (_isPermanentRejection(e.kind)) {
        await LocalLogStore.updateRunningEntrySyncStatus(
          idempotencyKey: idempotencyKey,
          syncStatus: 'rejected',
          rejectReason: e.reasonCode ?? e.kind.name,
        );
        return MotionLabUploadResult(
          outcome: MotionLabUploadOutcome.rejected,
          reasonCode: e.reasonCode,
          message: e.message,
          nextAvailableAt: e.nextAvailableAt,
        );
      }
      return MotionLabUploadResult(outcome: MotionLabUploadOutcome.pendingRetryable, message: e.message);
    } catch (_) {
      return MotionLabUploadResult(
        outcome: MotionLabUploadOutcome.pendingRetryable,
        message: 'Could not reach the server. Check your connection and try again.',
      );
    }
  }

  /// Attempts to upload a completed Bowling assessment. Same contract as
  /// [uploadPosture]/[uploadRunning].
  static Future<MotionLabUploadResult> uploadBowling({
    required String idempotencyKey,
    required DateTime assessedAt,
    required BowlingResults results,
    String? algorithmVersion,
    String? thresholdVersion,
    Map<String, dynamic>? captureQuality,
  }) async {
    try {
      final saved = await ApiService.createMotionLabAssessment(
        tool: MotionLabTool.bowling,
        assessedAt: assessedAt,
        results: results,
        idempotencyKey: idempotencyKey,
        algorithmVersion: algorithmVersion,
        thresholdVersion: thresholdVersion,
        captureQuality: captureQuality,
      );
      await LocalLogStore.updateBowlingEntrySyncStatus(
        idempotencyKey: idempotencyKey,
        syncStatus: 'synced',
        serverId: saved.id,
      );
      return MotionLabUploadResult(outcome: MotionLabUploadOutcome.synced, serverId: saved.id);
    } on MotionLabApiException catch (e) {
      if (_isPermanentRejection(e.kind)) {
        await LocalLogStore.updateBowlingEntrySyncStatus(
          idempotencyKey: idempotencyKey,
          syncStatus: 'rejected',
          rejectReason: e.reasonCode ?? e.kind.name,
        );
        return MotionLabUploadResult(
          outcome: MotionLabUploadOutcome.rejected,
          reasonCode: e.reasonCode,
          message: e.message,
          nextAvailableAt: e.nextAvailableAt,
        );
      }
      return MotionLabUploadResult(outcome: MotionLabUploadOutcome.pendingRetryable, message: e.message);
    } catch (_) {
      return MotionLabUploadResult(
        outcome: MotionLabUploadOutcome.pendingRetryable,
        message: 'Could not reach the server. Check your connection and try again.',
      );
    }
  }

  /// Rejections that retrying the identical request can never resolve:
  /// access/eligibility decisions (release holdback, subscription,
  /// cooldown) and a conflicting reuse of the idempotency key. Everything
  /// else (network, not-found, server error, expired auth) is treated as
  /// recoverable.
  static bool _isPermanentRejection(MotionLabErrorKind kind) => const {
        MotionLabErrorKind.forbidden,
        MotionLabErrorKind.cooldownActive,
        MotionLabErrorKind.conflict,
        MotionLabErrorKind.invalidRequest,
      }.contains(kind);
}

enum MotionLabUploadOutcome { synced, pendingRetryable, rejected }

class MotionLabUploadResult {
  final MotionLabUploadOutcome outcome;
  final String? serverId;
  final String? reasonCode;
  final String? message;
  final DateTime? nextAvailableAt;

  const MotionLabUploadResult({
    required this.outcome,
    this.serverId,
    this.reasonCode,
    this.message,
    this.nextAvailableAt,
  });
}
