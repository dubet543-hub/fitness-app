import '../api_service.dart';
import '../models/motion_lab_models.dart';

/// Merges this account's local Motion Lab history (including anything
/// still pending or rejected) with the server's confirmed records for the
/// same tool, into exactly the flat map shape each screen's existing
/// display widgets already expect — e.g. {trunkLean, kneeDrive, ...} for
/// Running, produced by each typed Results class's own toJson() — so no
/// display widget needs a new shape, only richer data feeding it.
///
/// Never throws: a backend that's unreachable, slow, or not yet enabled
/// (ENABLE_MOTION_LAB_API is off in production today) simply means the
/// merge falls back to local-only, the same as if the device were offline.
/// This is a read — it never grants or withholds permission to do
/// anything, so "backend unavailable" here is just "show what's on this
/// device," not a security decision.
class MotionLabHistoryService {
  MotionLabHistoryService._();

  static Future<List<Map<String, dynamic>>> merged({
    required MotionLabTool tool,
    required Future<List<Map<String, dynamic>>> Function() localHistory,
  }) async {
    final local = await localHistory();

    // Keyed by idempotencyKey so a server-confirmed record and its local
    // counterpart are recognized as the SAME assessment and merged into one
    // entry, never shown twice. Entries with no idempotencyKey at all
    // (shouldn't occur for anything saved through the current save flow,
    // but handled defensively) can't be deduped this way and are kept
    // as-is, unmerged.
    final byKey = <String, Map<String, dynamic>>{};
    final unkeyed = <Map<String, dynamic>>[];
    for (final entry in local) {
      final key = entry['idempotencyKey'];
      if (key is String) {
        byKey[key] = Map<String, dynamic>.from(entry);
      } else {
        unkeyed.add(Map<String, dynamic>.from(entry));
      }
    }

    List<MotionLabAssessment> serverItems = const [];
    try {
      final page = await ApiService.fetchMotionLabHistory(tool: tool, limit: 200);
      serverItems = page.items;
    } catch (_) {
      // Unreachable / not enabled / network error — proceed local-only.
    }

    for (final s in serverItems) {
      final existing = byKey[s.idempotencyKey];
      if (existing != null) {
        // Server confirmation is authoritative over a stale local flag —
        // e.g. the app closed right after a successful upload, before the
        // local entry's own status got updated.
        existing['syncStatus'] = 'synced';
        existing['serverId'] = s.id;
      } else {
        // A confirmed record this device has never seen locally — saved
        // from a different device. This is what makes cross-device
        // history work: it's shown even though it never touched this
        // device's LocalLogStore.
        byKey[s.idempotencyKey] = {
          ...s.results.toJson(),
          'date': s.assessedAt.toIso8601String(),
          'idempotencyKey': s.idempotencyKey,
          'syncStatus': 'synced',
          'serverId': s.id,
        };
      }
    }

    final merged = [...byKey.values, ...unkeyed];
    merged.sort((a, b) {
      final da = DateTime.tryParse(a['date'] as String? ?? '') ?? DateTime(0);
      final db = DateTime.tryParse(b['date'] as String? ?? '') ?? DateTime(0);
      return da.compareTo(db);
    });
    return merged;
  }
}
