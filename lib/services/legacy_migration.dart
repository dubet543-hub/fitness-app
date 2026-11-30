import 'dart:convert';

import '../models/motion_lab_models.dart';
import 'local_log_store.dart';

/// Classification of one legacy (pre-account-isolation) LocalLogStore
/// record, per Step 19C.5's rubric. This module only ever READS the
/// frozen legacy buckets (LocalLogStore.legacyUnscoped*History()) — it
/// never writes to them, never deletes them, and never uploads anything
/// anywhere. There is deliberately no network-calling method anywhere in
/// this file or in ApiService for the trusted migration endpoint added in
/// Step 19C.8 (`POST /api/admin/motion-lab/migrate`): that endpoint
/// requires an ADMIN-authenticated request, which the athlete-facing app
/// never holds and must never be given a reason to carry, per "do not
/// expose migration credentials in Flutter." An actual migration run is an
/// operator action against that backend endpoint directly (e.g. from a
/// trusted admin tool or script), never triggered from this app. What
/// this file provides is read-only classification and a preview summary
/// an operator could use to decide what, if anything, is even worth
/// attempting — see [LegacyMigrationService.preview].
enum LegacyRecordClassification {
  /// Would be safe to associate with an authenticated account — requires
  /// a verified owner id, which no current legacy record carries (see the
  /// module doc comment below). Nothing produced by [classify] today will
  /// ever actually be this value; it exists for a future explicit
  /// attribution flow to assign after verifying ownership out-of-band.
  verifiedOwner,

  /// No owner id is present on the record at all — true for every real
  /// legacy record in this app today, because the pre-isolation storage
  /// format never recorded one. The record itself is not proof of
  /// ownership (per Step 19C.5's explicit rule) and is preserved, not
  /// migrated, until an explicit recovery/attribution process resolves it.
  unverifiedOwner,

  /// The stored JSON for this entry couldn't be parsed into the shape the
  /// corresponding tool expects (bad date, missing fields, wrong types).
  /// Preserved separately for investigation, never silently dropped.
  malformed,
}

class LegacyRecordCandidate {
  final MotionLabTool tool;
  final Map<String, dynamic> rawEntry;
  final LegacyRecordClassification classification;
  final String? malformedReason;
  final DateTime? assessedAt;

  const LegacyRecordCandidate({
    required this.tool,
    required this.rawEntry,
    required this.classification,
    this.malformedReason,
    this.assessedAt,
  });
}

class LegacyInventoryReport {
  final Map<MotionLabTool, List<LegacyRecordCandidate>> byTool;

  const LegacyInventoryReport(this.byTool);

  int get totalRecords => byTool.values.fold(0, (sum, list) => sum + list.length);
  int countOf(LegacyRecordClassification c) =>
      byTool.values.expand((l) => l).where((r) => r.classification == c).length;
}

/// A compact, read-only summary of a [LegacyInventoryReport] — counts
/// only, suitable for a support/operator-facing display without pulling
/// the full record list into view. "Duplicate" and "already synchronised"
/// aren't distinct [LegacyRecordClassification] values here: a legacy
/// record (by definition, from before idempotencyKey/syncStatus existed)
/// has no way to be compared against server history at all, so every
/// structurally sound one is [LegacyRecordClassification.unverifiedOwner]
/// regardless of whether its content happens to match something already
/// migrated or saved live — only an actual migration attempt (via the
/// idempotency key an operator would assign it) could ever tell the two
/// apart, which is exactly what Step 19C.8's backend endpoint's own
/// 'duplicate'/'conflict' outcomes are for.
class MigrationPreview {
  final LegacyInventoryReport report;
  const MigrationPreview(this.report);

  int get totalRecords => report.totalRecords;
  int get unverifiedOwnerCount => report.countOf(LegacyRecordClassification.unverifiedOwner);
  int get verifiedOwnerCount => report.countOf(LegacyRecordClassification.verifiedOwner);
  int get malformedCount => report.countOf(LegacyRecordClassification.malformed);

  /// Per-tool breakdown, for a slightly more detailed display.
  Map<MotionLabTool, int> get countByTool =>
      {for (final entry in report.byTool.entries) entry.key: entry.value.length};

  /// True when there is nothing here an operator would need to act on.
  bool get isEmpty => totalRecords == 0;
}

/// Reads and classifies every legacy Motion Lab record on this device.
///
/// IMPORTANT, and the central finding of Step 19C.5: every real legacy
/// record predates any concept of a stored owner id — `addPostureEntry`
/// and its Running/Bowling equivalents never recorded one, because the
/// account-isolation feature (and the idempotencyKey/syncStatus fields
/// that came with it) didn't exist yet when they were written. That means
/// [classify] can only ever produce [LegacyRecordClassification.unverifiedOwner]
/// or [LegacyRecordClassification.malformed] for this app's actual data —
/// never [LegacyRecordClassification.verifiedOwner]. The `verifiedOwner`
/// path exists so a FUTURE, separate, explicit attribution UI (never a
/// one-click claim — see the module doc on [LegacyMigrationService]) has
/// somewhere to write its result into, not because today's classifier can
/// resolve ownership itself. A SharedPreferences record is not proof of
/// account ownership, full stop.
class LegacyMigrationService {
  LegacyMigrationService._();

  static Future<LegacyInventoryReport> classify() async {
    final byTool = <MotionLabTool, List<LegacyRecordCandidate>>{};
    byTool[MotionLabTool.posture] =
        await _classifyTool(MotionLabTool.posture, LocalLogStore.legacyUnscopedPostureHistory);
    byTool[MotionLabTool.running] =
        await _classifyTool(MotionLabTool.running, LocalLogStore.legacyUnscopedRunningHistory);
    byTool[MotionLabTool.bowling] =
        await _classifyTool(MotionLabTool.bowling, LocalLogStore.legacyUnscopedBowlingHistory);
    return LegacyInventoryReport(byTool);
  }

  /// A read-only summary suitable for showing someone deciding whether a
  /// migration is even worth attempting on this device — record counts by
  /// tool and classification, nothing more. Never triggers any network
  /// call or write; see the class doc comment for why no such call exists
  /// here at all.
  static Future<MigrationPreview> preview() async {
    final report = await classify();
    return MigrationPreview(report);
  }

  static Future<List<LegacyRecordCandidate>> _classifyTool(
    MotionLabTool tool,
    Future<List<Map<String, dynamic>>> Function() legacyHistoryFn,
  ) async {
    final raw = await legacyHistoryFn();
    final out = <LegacyRecordCandidate>[];
    for (final entry in raw) {
      final dateRaw = entry['date'];
      final assessedAt = dateRaw is String ? DateTime.tryParse(dateRaw) : null;
      if (assessedAt == null) {
        out.add(LegacyRecordCandidate(
          tool: tool, rawEntry: entry,
          classification: LegacyRecordClassification.malformed,
          malformedReason: 'missing or unparsable "date"',
        ));
        continue;
      }
      final resultsCheck = _validateResultsShape(tool, entry);
      if (resultsCheck != null) {
        out.add(LegacyRecordCandidate(
          tool: tool, rawEntry: entry,
          classification: LegacyRecordClassification.malformed,
          malformedReason: resultsCheck, assessedAt: assessedAt,
        ));
        continue;
      }
      // No ownership field exists on any legacy record format — see the
      // class doc comment. Every structurally sound record is therefore
      // unverifiedOwner, never verifiedOwner, until a separate attribution
      // process says otherwise.
      out.add(LegacyRecordCandidate(
        tool: tool, rawEntry: entry,
        classification: LegacyRecordClassification.unverifiedOwner,
        assessedAt: assessedAt,
      ));
    }
    return out;
  }

  /// Reuses the exact same validators the live save flow and the backend
  /// both already trust (via the typed Results classes), so "malformed"
  /// here means the same thing it would mean anywhere else in this app.
  static String? _validateResultsShape(MotionLabTool tool, Map<String, dynamic> entry) {
    try {
      switch (tool) {
        case MotionLabTool.posture:
          // A legacy on-device entry carries the old {mode, results} shape;
          // one saved by the current dual-view capture flow already has
          // {frontal, sagittal} — PostureResults.fromJson understands both,
          // but only when given the shape it actually matches: entry itself
          // for the current shape, or the reconstructed {mode, results} map
          // for the old one (entry also carries unrelated bookkeeping keys
          // like date/idempotencyKey that fromJson must not see as `mode`).
          entry.containsKey('mode')
              ? PostureResults.fromJson({'mode': entry['mode'], 'results': entry['results']})
              : PostureResults.fromJson({'frontal': entry['frontal'], 'sagittal': entry['sagittal']});
        case MotionLabTool.running:
          RunningResults.fromJson(entry);
        case MotionLabTool.bowling:
          BowlingResults.fromJson(entry);
      }
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  /// A stable, content-derived identifier for a legacy record, so
  /// classifying (or even migrating) the SAME record twice always
  /// produces the SAME key — the migration-side equivalent of the
  /// idempotency key a live save generates once and reuses on retry. Two
  /// genuinely different legacy records are vanishingly unlikely to
  /// collide (same tool, same exact timestamp down to the millisecond,
  /// same exact result values), and if they ever did, that's indistinguishable
  /// from a true duplicate anyway.
  static String stableMigrationKey(MotionLabTool tool, Map<String, dynamic> rawEntry) {
    final canonical = jsonEncode({'tool': tool.apiValue, 'entry': rawEntry});
    // A simple, dependency-free stable hash — not cryptographic, not
    // needed to be: this only has to be stable and low-collision for this
    // one athlete's own legacy records, the same bar newIdempotencyKey()
    // already clears for live saves.
    var hash = 0;
    for (final codeUnit in canonical.codeUnits) {
      hash = (hash * 31 + codeUnit) & 0x7fffffff;
    }
    return 'legacy-${tool.apiValue}-${hash.toRadixString(16)}';
  }
}
