// Dashboard → Motion Lab → <Tool> History — the full saved-assessment list
// (not just the latest one player_dashboard_screen.dart's summary card
// shows), with a reopenable detail view per entry.
//
// IMPORTANT, deliberate scope limit: no photo or pose/skeleton data is ever
// persisted anywhere — locally or server-side — for Posture, Running or
// Bowling (confirmed by reading every save path; see the Motion Lab
// history/sync services). Only the final computed measurements are ever
// saved. So this screen (and its detail view) shows measurements only —
// never a reconstructed skeleton image, which would be fabricated data
// this app never actually captured-and-kept.
import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../models/motion_lab_models.dart';
import '../widgets/finding_card.dart';

String _fmtDate(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return 'Unknown date';
  const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  return '${months[d.month - 1]} ${d.day}, ${d.year}';
}

double _num(dynamic v) => v is num ? v.toDouble() : 0.0;
String _cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// Parses an entry's raw `findings` JSON (if present) into typed [Finding]s.
/// A malformed/absent list is treated as "no findings" (legacy entry),
/// never as an error — matches this screen's general tolerance for older,
/// differently-shaped saved entries.
List<Finding> _parseFindings(dynamic raw) {
  if (raw is! List) return const [];
  final out = <Finding>[];
  for (final e in raw) {
    if (e is Map<String, dynamic>) {
      try {
        out.add(Finding.fromJson(e));
      } catch (_) {}
    }
  }
  return out;
}

/// True when this saved entry predates the scientific-accuracy upgrade (no
/// `algorithmVersion` recorded, locally or server-side) — never inferred
/// from the measurements themselves, only from this explicit absence. Mirrors
/// MotionLabAssessment.isLegacy for the locally-merged entry shape this
/// screen actually reads (see that getter's doc for why this is never
/// backfilled onto old records).
bool _isLegacyEntry(Map<String, dynamic> e) {
  final v = e['algorithmVersion'];
  return v is! String || v.isEmpty;
}

Widget _legacyBadge() => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: kCardAlt,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: kBorder, width: 0.6),
      ),
      child: const Text('Legacy · Not validated',
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: kTextMuted)),
    );

/// One tool's saved-assessment list, newest first (the entries passed in
/// are already the SAME merged local+server history
/// player_dashboard_screen.dart loads for its summary card — not refetched
/// here, so opening this screen never costs an extra round trip).
class MotionLabHistoryScreen extends StatelessWidget {
  final MotionLabTool tool;
  final List<Map<String, dynamic>> entries;
  const MotionLabHistoryScreen({super.key, required this.tool, required this.entries});

  String get _title => switch (tool) {
        MotionLabTool.posture => 'Posture History',
        MotionLabTool.running => 'Running History',
        MotionLabTool.bowling => 'Bowling History',
      };

  @override
  Widget build(BuildContext context) {
    // Newest first for browsing; the merge itself returns oldest-first
    // (chart-friendly order), so reverse only for this list's display.
    final sorted = entries.reversed.toList();
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(title: Text(_title)),
      body: sorted.isEmpty
          ? Center(
              child: Text(
                'No saved results yet',
                style: const TextStyle(color: kTextSecondary, fontSize: 15),
              ),
            )
          : ListView.separated(
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 24),
              itemCount: sorted.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) => _HistoryRow(
                tool: tool,
                entry: sorted[i],
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => MotionLabHistoryDetailScreen(tool: tool, entry: sorted[i]),
                  ),
                ),
              ),
            ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  final MotionLabTool tool;
  final Map<String, dynamic> entry;
  final VoidCallback onTap;
  const _HistoryRow({required this.tool, required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final date = _fmtDate(entry['date'] as String? ?? '');
    final syncStatus = entry['syncStatus'] as String?;
    final subtitle = switch (tool) {
      MotionLabTool.posture => _postureSubtitle(entry),
      MotionLabTool.running => 'Overall score ${_num(entry['overallScore']).toStringAsFixed(0)}/100',
      MotionLabTool.bowling => entry['type'] == 'spin' ? 'Spin bowling' : 'Fast bowling',
    };
    return Material(
      color: kCard,
      borderRadius: BorderRadius.circular(kRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () { hapticSelect(); onTap(); },
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(kRadius),
            border: Border.all(color: kBorder, width: 0.6),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Text(date, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary)),
                      if (_isLegacyEntry(entry)) ...[const SizedBox(width: 8), _legacyBadge()],
                    ]),
                    const SizedBox(height: 3),
                    Text(subtitle, style: const TextStyle(fontSize: 13, color: kTextSecondary)),
                    if (syncStatus == 'pending' || syncStatus == 'rejected') ...[
                      const SizedBox(height: 4),
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.cloud_off_rounded, size: 12, color: kWarn),
                        const SizedBox(width: 4),
                        Text(
                          syncStatus == 'pending' ? 'Not yet synced' : 'Rejected',
                          style: const TextStyle(fontSize: 11.5, color: kWarn),
                        ),
                      ]),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: kTextMuted, size: 20),
            ],
          ),
        ),
      ),
    );
  }

  String _postureSubtitle(Map<String, dynamic> e) {
    PostureResults? parsed;
    try {
      parsed = PostureResults.fromJson(e);
    } catch (_) {
      parsed = null;
    }
    if (parsed == null) return 'Unavailable';
    if (parsed.isComplete) return 'Frontal + Sagittal';
    if (parsed.frontal != null) return 'Frontal only (incomplete)';
    if (parsed.sagittal != null) return 'Sagittal only (incomplete)';
    return 'Incomplete';
  }
}

/// Reopens one saved assessment — measurements only (see file header for
/// why). Posture, with potentially two views, gets Frontal/Sagittal tabs;
/// Running/Bowling, always a single flat metric set, get a plain list.
class MotionLabHistoryDetailScreen extends StatelessWidget {
  final MotionLabTool tool;
  final Map<String, dynamic> entry;
  const MotionLabHistoryDetailScreen({super.key, required this.tool, required this.entry});

  @override
  Widget build(BuildContext context) {
    final date = _fmtDate(entry['date'] as String? ?? '');
    return switch (tool) {
      MotionLabTool.posture => _PostureDetail(date: date, entry: entry),
      MotionLabTool.running => _FlatDetail(
          title: 'Running form analysis',
          date: date,
          metrics: [
            ('Trunk lean', '${_num(entry['trunkLean']).toStringAsFixed(1)}°'),
            ('Knee drive', '${_num(entry['kneeDrive']).toStringAsFixed(0)}%'),
            ('Hip drop', '${_num(entry['hipDrop']).toStringAsFixed(1)}%'),
            ('Arm swing', '${_num(entry['armSwing']).toStringAsFixed(1)}°'),
            ('Head position', '${_num(entry['headPosition']).toStringAsFixed(1)}°'),
            ('Foot strike', entry['footStrike'] == null ? '—' : _cap('${entry['footStrike']}')),
            ('Cadence', '${_num(entry['cadence']).toStringAsFixed(0)} steps/min'),
            ('Overall score', '${_num(entry['overallScore']).toStringAsFixed(0)}/100'),
          ],
        ),
      MotionLabTool.bowling => _FlatDetail(
          title: entry['type'] == 'spin' ? 'Spin bowling analysis' : 'Fast bowling analysis',
          date: date,
          metrics: [
            ('Trunk lean', '${_num(entry['trunkLean']).toStringAsFixed(1)}°'),
            ('Bowling arm arc', '${_num(entry['armArc']).toStringAsFixed(1)}°'),
            ('Front knee angle', '${_num(entry['frontKnee']).toStringAsFixed(1)}°'),
            ('Head position', '${_num(entry['headPosition']).toStringAsFixed(1)}°'),
            ('Shoulder tilt', '${_num(entry['bodyTilt']).toStringAsFixed(1)}°'),
          ],
          isLegacy: _isLegacyEntry(entry),
          findings: _parseFindings(entry['findings']),
        ),
    };
  }
}

class _FlatDetail extends StatelessWidget {
  final String title;
  final String date;
  final List<(String, String)> metrics;
  // Additive, optional: a tool whose history detail hasn't been upgraded to
  // the Finding catalogue yet simply omits these (defaults show nothing
  // extra), so this widget stays safe to reuse while tools upgrade on their
  // own schedule.
  final bool isLegacy;
  final List<Finding> findings;
  const _FlatDetail({
    required this.title,
    required this.date,
    required this.metrics,
    this.isLegacy = false,
    this.findings = const [],
  });

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: kBg,
        appBar: AppBar(title: Text(title)),
        body: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 24),
          children: [
            Row(
              children: [
                Text(date, style: const TextStyle(fontSize: 14, color: kTextSecondary)),
                if (isLegacy) ...[const SizedBox(width: 8), _legacyBadge()],
              ],
            ),
            if (isLegacy) ...[
              const SizedBox(height: 8),
              const Text(
                'Saved before the Motion Lab scientific-accuracy upgrade — these measurements '
                'were never re-derived under the current terminology/interpretation system.',
                style: TextStyle(fontSize: 12.5, color: kTextMuted, height: 1.35),
              ),
            ],
            const SizedBox(height: 16),
            _MetricsCard(metrics: metrics),
            if (findings.isNotEmpty) ...[
              const SizedBox(height: 20),
              const Text('Scientific findings',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kTextPrimary)),
              const SizedBox(height: 8),
              FindingsSummaryTally(findings: findings),
              const SizedBox(height: 10),
              for (final f in findings) ...[
                FindingCard(finding: f),
                const SizedBox(height: 10),
              ],
            ],
          ],
        ),
      );
}

class _PostureDetail extends StatefulWidget {
  final String date;
  final Map<String, dynamic> entry;
  const _PostureDetail({required this.date, required this.entry});

  @override
  State<_PostureDetail> createState() => _PostureDetailState();
}

class _PostureDetailState extends State<_PostureDetail> with SingleTickerProviderStateMixin {
  late final TabController _tabController = TabController(length: 2, vsync: this);

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    PostureResults? parsed;
    try {
      parsed = PostureResults.fromJson(widget.entry);
    } catch (_) {
      parsed = null;
    }
    final frontal = parsed?.frontal?.results;
    final sagittal = parsed?.sagittal?.results;
    final frontalFindings = parsed?.frontal?.findings ?? const [];
    final sagittalFindings = parsed?.sagittal?.findings ?? const [];
    final isLegacy = _isLegacyEntry(widget.entry);

    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: const Text('Posture Assessment'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [Tab(text: 'FRONTAL'), Tab(text: 'SAGITTAL')],
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(kGutter, 10, kGutter, 0),
            child: Row(
              children: [
                Text(widget.date, style: const TextStyle(fontSize: 14, color: kTextSecondary)),
                if (isLegacy) ...[const SizedBox(width: 8), _legacyBadge()],
              ],
            ),
          ),
          if (isLegacy)
            Padding(
              padding: const EdgeInsets.fromLTRB(kGutter, 8, kGutter, 0),
              child: Text(
                'Saved before the Motion Lab scientific-accuracy upgrade — these measurements were '
                'never re-derived under the current terminology/interpretation system.',
                style: const TextStyle(fontSize: 12.5, color: kTextMuted, height: 1.35),
              ),
            ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _PostureViewPane(items: frontal, findings: frontalFindings),
                _PostureViewPane(items: sagittal, findings: sagittalFindings),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PostureViewPane extends StatelessWidget {
  final List<PostureResultItem>? items;
  final List<Finding> findings;
  const _PostureViewPane({required this.items, this.findings = const []});

  @override
  Widget build(BuildContext context) {
    final list = items;
    if (list == null || list.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            'This view was not captured for this assessment.',
            textAlign: TextAlign.center,
            style: TextStyle(color: kTextSecondary, fontSize: 14, height: 1.4),
          ),
        ),
      );
    }
    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 24),
      children: [
        if (findings.isNotEmpty) ...[
          const Text('FINDINGS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 1.1, color: kTextSecondary)),
          const SizedBox(height: 8),
          for (final f in findings) ...[
            FindingCard(finding: f),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 10),
        ],
        _MetricsCard(metrics: [for (final r in list) (r.label, r.value)]),
      ],
    );
  }
}

/// Shared read-only metrics card — same visual language (kCard/kBorder/
/// kRadius, no gradients/glows) as player_dashboard_screen.dart's own
/// result card, kept as a separate lightweight widget here since that
/// one's private to its own file.
class _MetricsCard extends StatelessWidget {
  final List<(String, String)> metrics;
  const _MetricsCard({required this.metrics});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: kCard,
          borderRadius: BorderRadius.circular(kRadius),
          border: Border.all(color: kBorder, width: 0.6),
        ),
        child: Column(
          children: [
            for (int i = 0; i < metrics.length; i++) ...[
              if (i > 0)
                const Padding(
                  padding: EdgeInsets.only(left: 16),
                  child: Divider(height: 0.6, thickness: 0.6, color: kBorder),
                ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(metrics[i].$1, style: const TextStyle(fontSize: 15, color: kTextSecondary)),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        metrics[i].$2,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.2),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      );
}
