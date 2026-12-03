import 'dart:math';
import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../api_service.dart';
import '../services/dashboard_metrics.dart';
import '../services/sleep_metrics.dart';
import '../widgets/common_widgets.dart';
import '../widgets/precision_luxe.dart';
import 'workload_monitor_screen.dart';
import '../services/entitlements.dart';
import '../widgets/feature_gate.dart';

// ── Data Models & series ────────────────────────────────────────────────────────
// The workload / recovery models live in dashboard_metrics.dart (single source
// of truth shared with the home dashboard rings). The series themselves are
// computed there from the signed-in athlete's real synced sessions and loaded
// via AthleteMetricsService. Aliased so this screen's references stay short.

typedef _WP = WorkPoint;
typedef _RP = RecoveryPoint;

// ── Screen ────────────────────────────────────────────────────────────────────

class PlayerStatsScreen extends StatefulWidget {
  /// Which tab to open first: 0 = Performance, 1 = Recovery, 2 = Today.
  final int initialTab;
  const PlayerStatsScreen({super.key, this.initialTab = 0});

  @override
  State<PlayerStatsScreen> createState() => _PDS();
}

class _PDS extends State<PlayerStatsScreen> with SingleTickerProviderStateMixin {
  String _athleteLabel = 'Athlete';
  String _range   = '28d';
  bool _showBreakdown = false; // Training/Skill panels collapsed by default
  AthleteMetrics? _metrics; // null while the initial load is in flight
  late final TabController _tabs;

  // ── Bowling Statistics (dashboard date-range section) ─────────────────────
  // Defaults to the last 7 days — an athlete opening this for the first
  // time sees something immediately rather than an empty range.
  late DateTime _bowlingFrom = DateTime.now().subtract(const Duration(days: 6));
  late DateTime _bowlingTo = DateTime.now();
  Map<String, dynamic>? _bowlingStats;
  bool _bowlingLoading = false;
  String? _bowlingError;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this, initialIndex: widget.initialTab.clamp(0, 2));
    // Identity chip only — the API is JWT-scoped, so every series below is
    // already the signed-in athlete's own data. No client-side selection.
    ApiService.getCachedUser().then((u) {
      if (u == null || !mounted) return;
      setState(() => _athleteLabel = u.name);
    });
    AthleteMetricsService.load().then((m) {
      if (!mounted) return;
      setState(() => _metrics = m);
    }).catchError((_) {
      if (!mounted) return;
      setState(() => _metrics = AthleteMetrics.empty);
    });
    _loadBowlingStats();
    // Ticks whenever a skill (or any) session is logged/edited elsewhere in
    // the app (see training_load_screen.dart's AthleteMetricsService.
    // invalidate() calls) — the same cross-screen refresh mechanism Home
    // already relies on, reused here instead of inventing a second one.
    AthleteMetricsService.revision.addListener(_onMetricsRevision);
  }

  void _onMetricsRevision() => _loadBowlingStats();

  Future<void> _loadBowlingStats() async {
    setState(() { _bowlingLoading = true; _bowlingError = null; });
    try {
      // Local calendar-day boundaries, converted to UTC instants here (on
      // the client, which actually knows the device's timezone) — the
      // backend only ever compares the exact instants it's given, same
      // division of responsibility as every session's own save already
      // uses (see training_load_screen.dart's now.toUtc()...).
      final fromBoundary = DateTime(_bowlingFrom.year, _bowlingFrom.month, _bowlingFrom.day);
      final toBoundary = DateTime(_bowlingTo.year, _bowlingTo.month, _bowlingTo.day, 23, 59, 59, 999);
      final stats = await ApiService.fetchBowlingStats(from: fromBoundary, to: toBoundary);
      if (!mounted) return;
      setState(() => _bowlingStats = stats);
    } catch (e) {
      if (!mounted) return;
      setState(() => _bowlingError = 'Could not load bowling statistics');
    } finally {
      if (mounted) setState(() => _bowlingLoading = false);
    }
  }

  Future<void> _pickBowlingDate({required bool isStart}) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: isStart ? _bowlingFrom : _bowlingTo,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
      helpText: isStart ? 'Start date' : 'End date',
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _bowlingFrom = picked;
        // Prevent End Date being earlier than Start Date.
        if (_bowlingTo.isBefore(_bowlingFrom)) _bowlingTo = _bowlingFrom;
      } else {
        _bowlingTo = picked;
        if (_bowlingFrom.isAfter(_bowlingTo)) _bowlingFrom = _bowlingTo;
      }
    });
    _loadBowlingStats();
  }

  @override
  void dispose() {
    _tabs.dispose();
    AthleteMetricsService.revision.removeListener(_onMetricsRevision);
    super.dispose();
  }

  AthleteMetrics get _m => _metrics ?? AthleteMetrics.empty;

  List<_WP> _filter(List<_WP> all) {
    final n = _range == '7d' ? 7 : _range == '14d' ? 14 : 28;
    return all.sublist(max(0, all.length - n));
  }

  List<_WP> get _trainData => _filter(_m.train);
  List<_WP> get _skillData => _filter(_m.skill);
  List<_WP> get _totalData => _filter(_m.total);
  List<_RP> get _wellData  => _m.recovery;
  List<SleepNight> get _sleepData => _m.sleep;

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: const Text('Dashboard'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(child: _athleteToggle()),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: kBorder, width: 0.6)),
            ),
            child: TabBar(
              controller: _tabs,
              onTap: (_) => hapticSelect(),
              tabs: const [
                Tab(text: 'Performance'),
                Tab(text: 'Recovery'),
                Tab(text: 'Today'),
              ],
            ),
          ),
        ),
      ),
      body: _metrics == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : TabBarView(
              controller: _tabs,
              children: [_performanceTab(), _recoveryTab(), _todayTab()],
            ),
    );
  }

  // ── Performance Tab ────────────────────────────────────────────────────────

  Widget _performanceTab() {
    if (!_m.hasLoadData || _totalData.isEmpty) {
      return _emptyState(
        icon: Icons.show_chart_rounded,
        title: 'No training data yet',
        hint: 'Log sessions to see your workload stats here.',
      );
    }
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _performanceHeadline(),
          const SizedBox(height: 20),

          const SectionHeader('Workload & ACWR'),
          const SizedBox(height: 4),
          const Text(
            'A concise summary — tap any card for the full Workload breakdown, '
            'including load history, Z-score trend and the session log.',
            style: TextStyle(fontSize: 12.5, color: kTextSecondary, height: 1.3),
          ),
          const SizedBox(height: 12),
          _rangeBar(),
          const SizedBox(height: 16),
          _acwrPanel('Daily total', _totalData, kViolet),
          const SizedBox(height: 14),
          _breakdownToggle(),
          if (_showBreakdown) ...[
            const SizedBox(height: 14),
            _acwrPanel('Training workload', _trainData, kSky),
            const SizedBox(height: 12),
            _acwrPanel('Skill workload', _skillData, kSuccess),
          ],
        ],
      ),
    );
  }

  /// Progressive disclosure (Task 3): the daily-total ACWR + load/exertion
  /// pair covers what most visits need; Training/Skill breakdowns are the
  /// same real data, just tucked behind this toggle instead of always
  /// consuming six full-height cards of scroll.
  Widget _breakdownToggle() {
    return Semantics(
      button: true,
      label: _showBreakdown ? 'Hide training and skill breakdown' : 'Show training and skill breakdown',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(kRadiusSm),
        onTap: () { hapticSelect(); setState(() => _showBreakdown = !_showBreakdown); },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Text(
                _showBreakdown ? 'Hide training & skill breakdown' : 'Show training & skill breakdown',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: kAccent),
              ),
              const SizedBox(width: 4),
              AnimatedRotation(
                turns: _showBreakdown ? 0.5 : 0,
                duration: const Duration(milliseconds: 180),
                child: const Icon(Icons.expand_more_rounded, size: 20, color: kAccent),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Headline KPI block: Overall performance (today's performancePct, same
  /// formula/value the Home screen shows) with a shape-based trend arrow,
  /// Readiness/Recovery and Exertion as secondary stats (same HomeMetrics
  /// fields Home uses — "Readiness" and "Recovery" are the same underlying
  /// metric in this app's data model, not two separate calculations), and a
  /// compact historical trend line built from the already-computed
  /// performanceTrend series. No new metric or threshold is introduced here.
  Widget _performanceHeadline() {
    final home = _m.homeMetrics();
    final trend = home.performanceTrend;
    final recoverySlice = _wellData.length > trend.length
        ? _wellData.sublist(_wellData.length - trend.length)
        : _wellData;
    final trendLabels = recoverySlice.length == trend.length
        ? recoverySlice.map((r) => r.d).toList()
        : const <String>[];

    bool? trendUp;
    if (trend.length >= 2) {
      final d = trend.last - trend[trend.length - 2];
      if (d.abs() >= 1) trendUp = d > 0;
    }

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('OVERALL PERFORMANCE',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 1.1, color: kTextSecondary)),
          const SizedBox(height: 4),
          const Text(
            "Compares today's training exertion with your readiness — not a fitness score. "
            'A rest day can score low here even with strong readiness.',
            style: TextStyle(fontSize: 12.5, color: kTextSecondary, height: 1.35),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(
                      text: '${(home.performancePct * 100).round()}',
                      style: const TextStyle(fontSize: 44, fontWeight: FontWeight.w700, color: kAccent,
                          letterSpacing: -1.4, height: 1, fontFeatures: _kTabular),
                    ),
                    const TextSpan(text: '%', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: kTextSecondary)),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trendUp != null) ...[
                const SizedBox(width: 8),
                Padding(padding: const EdgeInsets.only(bottom: 6), child: TrendArrow(up: trendUp)),
              ],
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: StatTile(
                  label: 'READINESS / RECOVERY',
                  value: (home.recoveryPct * 100).round().toString(),
                  unit: '%',
                ),
              ),
              Expanded(
                child: StatTile(
                  label: 'EXERTION',
                  value: home.todayExertion.toStringAsFixed(1),
                  unit: '/10',
                ),
              ),
            ],
          ),
          if (trend.length >= 2) ...[
            const SizedBox(height: 20),
            Text('Training trend · last ${trend.length} check-ins',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextSecondary)),
            const SizedBox(height: 8),
            MiniTrendChart(values: trend, labels: trendLabels, color: kAccent, height: 70),
          ],
        ],
      ),
    );
  }

  Widget _acwrPanel(String title, List<_WP> data, Color color) {
    if (data.isEmpty) return const SizedBox.shrink();
    final last   = data.last;
    final zColor = _acwrColor(last.acwr);
    final zLabel = _acwrZone(last.acwr);
    return _panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: _seriesTitle(title, color)),
          Semantics(
            button: true,
            label: 'Opens workload monitor',
            excludeSemantics: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () { hapticSelect(); FeatureGate.push(context, FeatureKeys.workloadMonitoring, () => const WorkloadMonitorScreen()); },
              child: const Padding(
                padding: EdgeInsets.all(4),
                child: Icon(Icons.chevron_right_rounded, size: 20, color: kTextMuted),
              ),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Text.rich(TextSpan(children: [
            TextSpan(text: last.acwr.toStringAsFixed(2), style: _kHeroValue),
            const TextSpan(text: '  ACWR', style: _kUnit),
          ])),
          const Spacer(),
          _StatusDot(color: zColor, label: zLabel),
        ]),
        const SizedBox(height: 4),
        const Text(
          'Ratio of recent to rolling-average load · 0.8–1.3 sweet spot, 1.3–1.5 caution, above danger',
          style: TextStyle(fontSize: 11.5, color: kTextSecondary, height: 1.3),
        ),
        const SizedBox(height: 12),
        _AcwrSparkChart(data: data, color: color),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: _statPill('Load', last.load > 0 ? last.load.toStringAsFixed(0) : '—')),
          Expanded(child: _statPill('Exertion', last.exertion.toStringAsFixed(1))),
        ]),
      ]),
    );
  }

  // ── Recovery Tab ──────────────────────────────────────────────────────────

  Widget _recoveryTab() {
    if (!_m.hasRecoveryData) {
      return _emptyState(
        icon: Icons.favorite_outline_rounded,
        title: 'No recovery data yet',
        hint: 'Complete a wellness check-in to see your recovery stats here.',
      );
    }
    final well   = _wellData;
    final last7  = well.sublist(max(0, well.length - 7));
    final avgPct = last7.map((r) => r.readinessPct).reduce((a, b) => a + b) / last7.length;
    final todayR = well.last.readinessPct;

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 32),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _recoveryHeadline(avgPct, todayR, well),
        const SizedBox(height: 12),

        // Cumulative recovery score (PDF: total of 4 metrics, lines at 8 & 13)
        // Sliced to the last 14 check-ins so the chart keeps its density now
        // that the real series can span up to ~90 days.
        _cumulativeScorePanel(well.sublist(max(0, well.length - 14))),
        const SizedBox(height: 12),

        // Sleep summary (efficiency, debt, overall summary, 7-night trend)
        _sleepData.isEmpty ? _noSleepNote() : _sleepSummaryPanel(_sleepData),
        const SizedBox(height: 12),

        _dailyMetricsPanel(well),
      ]),
    );
  }

  /// Headline: 7-day average readiness (same formula/thresholds as before —
  /// no ring. Precision Luxe already moved Home off circular gauges; Recovery
  /// follows the same number-led language rather than adding a third shape.
  /// The trend arrow is a genuine comparison (today vs. the 7-day average
  /// backing the headline), not an invented metric.
  Widget _recoveryHeadline(double avgPct, double todayR, List<_RP> well) {
    final delta = todayR - avgPct;
    final trendUp = delta.abs() < 0.02 ? null : delta > 0;
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('RECOVERY',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 1.1, color: kTextSecondary)),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(
                      text: '${(avgPct * 100).round()}',
                      style: const TextStyle(fontSize: 44, fontWeight: FontWeight.w700, color: kViolet,
                          letterSpacing: -1.4, height: 1, fontFeatures: _kTabular),
                    ),
                    const TextSpan(text: '%', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: kTextSecondary)),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trendUp != null) ...[
                const SizedBox(width: 8),
                Padding(padding: const EdgeInsets.only(bottom: 6), child: TrendArrow(up: trendUp)),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(_readinessLabel(avgPct),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.2)),
          const SizedBox(height: 2),
          Text('7-day average · today ${(todayR * 100).round()}%',
              style: const TextStyle(fontSize: 13, color: kTextSecondary)),
          const SizedBox(height: 14),
          Wrap(spacing: 12, runSpacing: 6, children: [
            _microBadge('Sleep',    well.last.sleep),
            _microBadge('Wellness', well.last.wellness),
            _microBadge('Soreness', well.last.soreness),
            _microBadge('Fatigue',  well.last.fatigue),
          ]),
        ],
      ),
    );
  }

  /// Compact: all four 1–5 wellness metrics in one card, each a slim 7-day
  /// severity bar row, instead of four separate full-height panels.
  Widget _dailyMetricsPanel(List<_RP> well) {
    final dates = well.map((r) => r.d).toList();
    final last7d = dates.sublist(max(0, dates.length - 7));
    final metrics = <(String, List<int>, Color)>[
      ('Sleep quality',   well.map((r) => r.sleep).toList(),    kSleep),
      ('Wellness',        well.map((r) => r.wellness).toList(), kAccent),
      ('Muscle soreness', well.map((r) => r.soreness).toList(), kWarn),
      ('Fatigue',         well.map((r) => r.fatigue).toList(),  kDanger),
    ];
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle('Daily wellness metrics'),
          const SizedBox(height: 2),
          Text(
            '1 = excellent, 5 = poor · last 7 check-ins'
            '${last7d.length >= 2 ? ' (${_shortDate(last7d.first)} – ${_shortDate(last7d.last)})' : ''}',
            style: const TextStyle(fontSize: 12.5, color: kTextSecondary),
          ),
          for (int i = 0; i < metrics.length; i++) ...[
            SizedBox(height: i == 0 ? 10 : 8),
            if (i > 0) ...[
              const Divider(height: 0.6, thickness: 0.6, color: kBorder),
              const SizedBox(height: 8),
            ],
            _metricBarsRow(metrics[i].$1, metrics[i].$2, metrics[i].$3, dates),
          ],
        ],
      ),
    );
  }

  Widget _metricBarsRow(String title, List<int> values, Color color, List<String> dates) {
    final last7v = values.sublist(max(0, values.length - 7));
    final last7d = dates.sublist(max(0, dates.length - 7));
    final cur    = last7v.last;
    final col    = cur <= 2 ? kAccent : cur == 3 ? kWarn : kDanger;
    // Bare day number ("08"), except right after a month boundary ("08 Nov")
    // — unambiguous without crowding every one of the 7 narrow bar labels.
    final barLabels = <String>[];
    String? prevMonth;
    for (final d in last7d) {
      final parts = d.split('/');
      final month = parts.length == 2 ? parts[1] : null;
      barLabels.add(month != prevMonth ? _shortDate(d) : parts[0]);
      prevMonth = month;
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: _seriesTitle(title, color)),
        const SizedBox(width: 8),
        _StatusDot(color: col, label: '$cur — ${_ratingLabel(cur)}'),
      ]),
      const SizedBox(height: 8),
      SizedBox(
        height: 80,
        child: CustomPaint(
          painter: _MetricBarsPainter(values: last7v, labels: barLabels, color: color),
          size: Size.infinite,
        ),
      ),
    ]);
  }

  // ── Cumulative Recovery Score Panel ─────────────────────────────────────────

  Widget _cumulativeScorePanel(List<_RP> well) {
    final totals = well.map((r) => r.sleep + r.wellness + r.soreness + r.fatigue).toList();
    final cur    = totals.last;
    final col    = cur <= 8 ? kAccent : cur <= 13 ? kWarn : kDanger;
    final zone   = cur <= 8 ? 'Optimal recovery' : cur <= 13 ? 'Monitor — moderate load' : 'High exertion — intervene';
    return _panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _cardTitle('Cumulative recovery score'),
      const SizedBox(height: 10),
      Row(children: [
        Text.rich(TextSpan(children: [
          TextSpan(text: '$cur', style: _kHeroValue),
          const TextSpan(text: ' / 20', style: _kUnit),
        ])),
        const SizedBox(width: 12),
        Flexible(child: _StatusDot(color: col, label: zone, flexible: true)),
      ]),
      const SizedBox(height: 4),
      const Text('Total of Sleep + Wellness + Soreness + Fatigue',
          style: TextStyle(fontSize: 13, color: kTextSecondary)),
      const SizedBox(height: 14),
      _CumulativeScoreChart(totals: totals, dates: well.map((r) => r.d).toList()),
      const SizedBox(height: 10),
      Wrap(spacing: 14, runSpacing: 6, children: [
        _ldot(kAccent, '≤ 8 Optimal'),
        _ldot(kWarn,   '8–13 Caution'),
        _ldot(kDanger, '> 13 Risk'),
      ]),
      const SizedBox(height: 6),
      const Text('Tap a point to inspect that day',
          style: TextStyle(fontSize: 11.5, color: kTextSecondary)),
    ]));
  }

  // ── Sleep Summary Panel ─────────────────────────────────────────────────────

  Widget _sleepSummaryPanel(List<SleepNight> sleep) {
    // All four headline figures come straight from the sheet formulae:
    // sleep time (1), 7-day average (3), efficiency (5) and sleep debt (6).
    final i       = sleep.length - 1;
    final last    = sleep[i];
    final avgMins = averageSleepMinutes(sleep, i);   // null until 7 nights are logged
    final debt    = sleepDebtMinutes(sleep, i);      // null = no avg yet, or no debt that night
    final effPct  = last.efficiency * 100;

    final effCol  = effPct >= 85 ? kAccent : effPct >= 75 ? kWarn : kDanger;
    // Debt is measured against the athlete's own weekly average, so an hour
    // behind is already meaningful — much tighter thresholds than a fixed need.
    final debtCol = debt == null || debt <= 30
        ? kAccent
        : debt <= 60 ? kWarn : kDanger;

    // Branches reuse effCol/debtCol — the same classification already shown
    // next to Efficiency/Sleep debt above — rather than adding a second,
    // separate set of thresholds just for the sentence. That keeps the text
    // honest about which of the two is actually the issue: the old single
    // "adequate but inconsistent" catch-all could tell someone to "lift
    // efficiency" even when efficiency was already in the good band and only
    // debt wasn't, which the data didn't support.
    final summary = avgMins == null
        ? 'Log 7 nights of sleep to unlock your rolling 7-day average and sleep debt.'
        : effCol == kAccent && debtCol == kAccent
            ? 'Sleep is restorative — efficiency is high and last night held the weekly average. Maintain current routine.'
            : debtCol == kDanger
                ? 'Last night fell more than an hour below the 7-day average. Prioritise an earlier bedtime tonight and a recovery nap.'
                : effCol == kAccent
                    ? "Efficiency is solid — last night ran a little behind your 7-day average. Tonight's duration is what to watch, not efficiency."
                    : debtCol == kAccent
                        ? 'Sleep duration is on track; efficiency has room to improve — fewer disturbances or a steadier wind-down may help.'
                        : 'Sleep is adequate but inconsistent. Aim for steadier bedtimes to lift efficiency and clear debt.';

    return _panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: _cardTitle('Sleep summary')),
        Text('In bed ${formatHhMm(last.timeInBedMinutes)}',
            style: const TextStyle(fontSize: 13, color: kTextSecondary)),
      ]),
      const SizedBox(height: 16),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: _sleepStat('Sleep time', formatHhMm(last.sleepMinutes), 'last night')),
        const SizedBox(width: 12),
        Expanded(child: _sleepStat(
          '7-day average',
          avgMins == null ? '—' : formatHhMm(avgMins),
          avgMins == null ? 'needs 7 nights' : 'rolling',
        )),
      ]),
      const SizedBox(height: 16),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: _sleepStat('Efficiency', '${effPct.toStringAsFixed(0)}%', 'asleep / in bed',
            status: effCol)),
        const SizedBox(width: 12),
        Expanded(child: _sleepStat(
          'Sleep debt',
          debt == null ? '—' : formatHhMm(debt),
          avgMins == null ? 'needs 7 nights' : (debt == null ? 'at or above avg' : 'vs 7-day avg'),
          // No dot until there is a 7-day average to measure debt against.
          status: avgMins == null ? null : debtCol,
        )),
      ]),
      if (sleep.length >= 2) ...[
        const SizedBox(height: 18),
        // "Logged" nights, not "last 7 nights" — AthleteMetrics.sleep only
        // contains nights with bed/wake times actually recorded, so these 7
        // entries can span more calendar days than 7 when a night was
        // missed; the label says so rather than implying consecutive nights.
        const Text('Sleep duration · last 7 logged nights',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextSecondary, letterSpacing: 0.3)),
        const SizedBox(height: 8),
        MiniTrendChart(
          values: sleep.sublist(max(0, sleep.length - 7)).map((n) => n.sleepHours).toList(),
          labels: sleep.sublist(max(0, sleep.length - 7)).map((n) => _shortDate(n.d)).toList(),
          color: kSleep,
          height: 56,
        ),
      ],
      const SizedBox(height: 16),
      const Divider(height: 0.6, thickness: 0.6, color: kBorder),
      const SizedBox(height: 14),
      Text(summary, style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.45)),
    ]));
  }

  /// One sleep figure: label (with a status dot when it carries a verdict),
  /// value, and a small qualifier underneath.
  Widget _sleepStat(String label, String value, String sub, {Color? status}) => MergeSemantics(
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        if (status != null) ...[_dot(status), const SizedBox(width: 6)],
        Flexible(child: Text(label, style: _kLabel, maxLines: 1, overflow: TextOverflow.ellipsis)),
      ]),
      const SizedBox(height: 4),
      Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: kTextPrimary,
          letterSpacing: -0.6, height: 1.1, fontFeatures: _kTabular)),
      const SizedBox(height: 2),
      Text(sub, style: const TextStyle(fontSize: 12, color: kTextMuted)),
    ]),
  );

  Widget _noSleepNote() => _panel(child: const Row(children: [
    Icon(Icons.bedtime_outlined, size: 20, color: kTextSecondary),
    SizedBox(width: 12),
    Expanded(child: Text(
        'No sleep data logged yet — log bed and wake times to see sleep stats here.',
        style: TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4))),
  ]));

  // ── Today Tab ─────────────────────────────────────────────────────────────

  Widget _todayTab() {
    // train/skill/total are built on the same day grid, so one emptiness check
    // covers all three. Bowling Statistics has its own independent data
    // source (a date range the athlete picks, not "today"), so it is never
    // gated behind this — a player can have bowled plenty in their chosen
    // range with zero *recent* training/skill activity.
    if (_m.total.isEmpty) {
      return SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 32),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _emptyState(
            icon: Icons.local_fire_department_outlined,
            title: 'No data for today yet',
            hint: "Log a session or wellness check-in to see today's summary here.",
          ),
          const SizedBox(height: 20),
          const SectionHeader('Bowling Statistics'),
          const SizedBox(height: 8),
          _bowlingStatsSection(),
        ]),
      );
    }
    final train = _m.train.last;
    final skill = _m.skill.last;
    final total = _m.total.last;
    final well  = _m.recovery.isEmpty ? null : _m.recovery.last;
    final sleep = _sleepData.isEmpty ? null : _sleepData.last;

    // recovery/sleep are sparse lists (only logged days exist at all), unlike
    // train/skill/total which are zero-padded through today — so these are
    // the only two categories where "is this actually from today" can be
    // verified at all. See Step 10 report for why Training/Skill/Body
    // composition are not given the same completed/not-logged treatment.
    final wellnessToday = well != null && well.d == total.d;
    final sleepToday    = sleep != null && sleep.d == total.d;

    final readyCol = well == null
        ? kTextMuted
        : well.readinessPct >= 0.6 ? kAccent
        : well.readinessPct >= 0.35 ? kWarn
        : kDanger;

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 32),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _todayOverview(total, train, skill, wellnessToday, sleepToday),
        const SizedBox(height: 20),

        const SectionHeader('Training & skill activity'),
        const SizedBox(height: 8),
        _panel(
          child: Column(children: [
            _todayActivityRow('Training', train, kSky),
            const Divider(height: 0.6, thickness: 0.6, color: kBorder),
            _todayActivityRow('Skill', skill, kSuccess),
            const Divider(height: 0.6, thickness: 0.6, color: kBorder),
            _todayActivityRow('Daily total', total, kViolet),
          ]),
        ),
        const SizedBox(height: 20),

        const SectionHeader('Daily workload breakdown'),
        const SizedBox(height: 8),
        _workloadBreakdown(train, skill, total),
        const SizedBox(height: 20),

        const SectionHeader('Wellness & recovery'),
        const SizedBox(height: 8),
        _todayWellnessPanel(well, sleep, wellnessToday, sleepToday, readyCol),
        const SizedBox(height: 20),

        const SectionHeader('Bowling Statistics'),
        const SizedBox(height: 8),
        _bowlingStatsSection(),
      ]),
    );
  }

  /// Daily overview: date, the one genuinely new headline this tab needs
  /// (today's raw AU load — Home shows percentages/0-10 scales, never the
  /// raw workload number), compact secondary stats, and real logging status
  /// for the two categories that can actually be verified (see _todayTab).
  Widget _todayOverview(_WP total, _WP train, _WP skill, bool wellnessToday, bool sleepToday) {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text("TODAY'S OVERVIEW",
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 1.1, color: kTextSecondary)),
          const SizedBox(height: 4),
          Semantics(
            header: true,
            child: Text(_fmtLongDate(total.date),
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.3)),
          ),
          const SizedBox(height: 16),
          Text.rich(TextSpan(children: [
            TextSpan(
              text: total.load > 0 ? total.load.toStringAsFixed(0) : '0',
              style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w700, color: kViolet,
                  letterSpacing: -1.2, height: 1, fontFeatures: _kTabular),
            ),
            const TextSpan(text: '  AU', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextSecondary)),
          ])),
          const SizedBox(height: 2),
          const Text("Today's total workload", style: TextStyle(fontSize: 13, color: kTextSecondary)),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: _statPill('Training', train.load > 0 ? train.load.toStringAsFixed(0) : '0')),
            Expanded(child: _statPill('Skill', skill.load > 0 ? skill.load.toStringAsFixed(0) : '0')),
            Expanded(child: _statPill('Exertion', total.exertion.toStringAsFixed(1))),
          ]),
          const SizedBox(height: 16),
          const Divider(height: 0.6, thickness: 0.6, color: kBorder),
          const SizedBox(height: 12),
          Wrap(spacing: 16, runSpacing: 8, children: [
            _loggedChip('Wellness', wellnessToday),
            _loggedChip('Sleep', sleepToday),
          ]),
        ],
      ),
    );
  }

  Widget _loggedChip(String label, bool logged) {
    final color = logged ? kAccent : kTextSecondary;
    return Semantics(
      label: logged ? '$label logged today' : '$label not yet logged today',
      excludeSemantics: true,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(logged ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, size: 15, color: color),
        const SizedBox(width: 6),
        Text(logged ? '$label logged' : '$label not yet logged',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: logged ? kTextPrimary : kTextSecondary)),
      ]),
    );
  }

  /// Compact row: label, Load + Exertion inline, ACWR + zone at the end.
  /// Same real fields the old session card showed — Session type, duration
  /// and "logged time" are NOT in WorkPoint and are not fabricated here; see
  /// the Step 10 report.
  Widget _todayActivityRow(String title, _WP pt, Color color) {
    final zColor = _acwrColor(pt.acwr);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary)),
            const SizedBox(height: 4),
            Row(children: [
              _miniStat('Load', pt.load > 0 ? pt.load.toStringAsFixed(0) : '0'),
              const SizedBox(width: 16),
              _miniStat('Exertion', pt.exertion.toStringAsFixed(1)),
            ]),
          ]),
        ),
        const SizedBox(width: 12),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text.rich(TextSpan(children: [
            TextSpan(
              text: pt.acwr.toStringAsFixed(2),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kTextPrimary,
                  letterSpacing: -0.3, fontFeatures: _kTabular),
            ),
            const TextSpan(text: ' ACWR', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: kTextSecondary)),
          ])),
          const SizedBox(height: 3),
          _StatusDot(color: zColor, label: _acwrZone(pt.acwr)),
        ]),
      ]),
    );
  }

  /// Original (to this app), non-misleading visualisation: three flat bars
  /// on one shared AU scale. Only Load is shown here, because Load is the
  /// one quantity that's genuinely additive/comparable across the three
  /// series (Daily total = Training + Skill, by construction in
  /// dashboard_metrics.dart) — ACWR and Exertion are per-series derived
  /// values on different scales and are not given a shared-bar treatment.
  Widget _workloadBreakdown(_WP train, _WP skill, _WP total) {
    final maxLoad = [train.load, skill.load, total.load].reduce(max).clamp(1.0, double.infinity);
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle('Workload breakdown'),
          const SizedBox(height: 2),
          const Text('Training and Skill load, and how they combine into the Daily total — all in AU.',
              style: TextStyle(fontSize: 12.5, color: kTextSecondary, height: 1.3)),
          const SizedBox(height: 18),
          _workloadBar('Training', train.load, maxLoad, kSky),
          const SizedBox(height: 14),
          _workloadBar('Skill', skill.load, maxLoad, kSuccess),
          const SizedBox(height: 14),
          _workloadBar('Daily total', total.load, maxLoad, kViolet),
        ],
      ),
    );
  }

  Widget _workloadBar(String label, double load, double maxLoad, Color color) {
    final frac = (load / maxLoad).clamp(0.0, 1.0);
    return Semantics(
      label: '$label load ${load.toStringAsFixed(0)} AU',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kTextSecondary))),
            Text('${load > 0 ? load.toStringAsFixed(0) : '0'} AU',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextPrimary, fontFeatures: _kTabular)),
          ]),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 8,
              child: Stack(children: [
                Container(color: kBorderBright),
                FractionallySizedBox(widthFactor: frac, child: Container(color: color)),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  /// Wellness/recovery, scoped to today where the data actually supports it
  /// — falls back to the most recent check-in with an honest "from [date]"
  /// note rather than silently relabelling older data as today's. Links to
  /// the Recovery tab (existing TabController, no new route) instead of
  /// duplicating its full chart set.
  Widget _todayWellnessPanel(_RP? well, SleepNight? sleep, bool wellnessToday, bool sleepToday, Color readyCol) {
    if (well == null) {
      return _panel(child: const Row(children: [
        Icon(Icons.favorite_outline_rounded, size: 20, color: kTextSecondary),
        SizedBox(width: 12),
        Expanded(child: Text(
            'No wellness check-in yet — complete one to see readiness here.',
            style: TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4))),
      ]));
    }
    return _panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: _cardTitle(wellnessToday ? "Today's readiness" : 'Readiness — last check-in')),
        _dot(readyCol),
        const SizedBox(width: 6),
        Text('${(well.readinessPct * 100).round()}%',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: kTextPrimary,
                letterSpacing: -0.3, fontFeatures: _kTabular)),
      ]),
      if (!wellnessToday) ...[
        const SizedBox(height: 2),
        Text('From ${_shortDate(well.d)} — no check-in logged today yet.',
            style: const TextStyle(fontSize: 12, color: kTextSecondary)),
      ],
      const SizedBox(height: 16),
      Row(children: [
        Expanded(child: _readyBadge('Sleep',    well.sleep)),
        Expanded(child: _readyBadge('Wellness', well.wellness)),
        Expanded(child: _readyBadge('Soreness', well.soreness)),
        Expanded(child: _readyBadge('Fatigue',  well.fatigue)),
      ]),
      if (sleep != null) ...[
        const SizedBox(height: 16),
        const Divider(height: 0.6, thickness: 0.6, color: kBorder),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: _statPill('Sleep time', formatHhMm(sleep.sleepMinutes))),
          Expanded(child: _statPill('Efficiency', '${(sleep.efficiency * 100).toStringAsFixed(0)}%')),
        ]),
        if (!sleepToday) ...[
          const SizedBox(height: 6),
          Text('Sleep from ${_shortDate(sleep.d)}.', style: const TextStyle(fontSize: 11.5, color: kTextSecondary)),
        ],
      ],
      const SizedBox(height: 16),
      Semantics(
        button: true,
        label: 'View full recovery analysis. Opens Recovery tab.',
        excludeSemantics: true,
        child: InkWell(
          onTap: () { hapticSelect(); _tabs.animateTo(1); },
          borderRadius: BorderRadius.circular(8),
          child: const Padding(
            padding: EdgeInsets.symmetric(vertical: 2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('View full recovery analysis', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kViolet)),
              SizedBox(width: 4),
              Icon(Icons.arrow_forward_rounded, size: 14, color: kViolet),
            ]),
          ),
        ),
      ),
    ]));
  }

  // ── Shared Widgets ─────────────────────────────────────────────────────────

  // Tab-level empty state: plain icon, title, one line of guidance.
  Widget _emptyState({
    required IconData icon,
    required String title,
    required String hint,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: kTextMuted),
            const SizedBox(height: 16),
            Text(title,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kTextPrimary)),
            const SizedBox(height: 6),
            Text(hint, textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4)),
          ],
        ),
      ),
    );
  }

  // Read-only identity chip — shows the signed-in athlete, not a switcher.
  Widget _athleteToggle() {
    return Semantics(
      label: 'Signed in as $_athleteLabel',
      excludeSemantics: true,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: kCard,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: kBorder, width: 0.6),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.person_outline_rounded, size: 15, color: kTextSecondary),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(
              _athleteLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kTextSecondary),
            ),
          ),
        ]),
      ),
    );
  }

  /// Segmented control for the 7 / 14 / 28-day window.
  Widget _rangeBar() {
    const keys   = ['7d', '14d', '28d'];
    const labels = ['7 days', '14 days', '28 days'];
    return Container(
      height: 44,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(kRadiusSm),
        border: Border.all(color: kBorder, width: 0.6),
      ),
      child: Row(children: List.generate(3, (i) {
        final active = _range == keys[i];
        return Expanded(child: Semantics(
          button: true,
          selected: active,
          label: labels[i],
          excludeSemantics: true,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(9),
              onTap: () {
                if (!active) hapticSelect();
                setState(() => _range = keys[i]);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: active ? kBorderBright : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(labels[i],
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? kTextPrimary : kTextSecondary,
                    )),
              ),
            ),
          ),
        ));
      })),
    );
  }

  /// Label over value, used under the ACWR sparklines.
  Widget _statPill(String label, String value) => MergeSemantics(
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: _kLabel),
      const SizedBox(height: 2),
      Text(value, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kTextPrimary,
          letterSpacing: -0.3, fontFeatures: _kTabular)),
    ]),
  );

  Widget _miniStat(String label, String value) => Text.rich(TextSpan(children: [
    TextSpan(text: '$label ', style: const TextStyle(fontSize: 13, color: kTextSecondary)),
    TextSpan(text: value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextPrimary,
        fontFeatures: _kTabular)),
  ]));

  Widget _microBadge(String label, int value) {
    final col = value <= 2 ? kAccent : value == 3 ? kWarn : kDanger;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _dot(col, size: 6),
      const SizedBox(width: 5),
      Text('$label $value', style: const TextStyle(fontSize: 12, color: kTextSecondary)),
    ]);
  }

  Widget _readyBadge(String label, int value) {
    final col = value <= 2 ? kAccent : value == 3 ? kWarn : kDanger;
    return MergeSemantics(
      child: Column(children: [
        Text('$value', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kTextPrimary,
            letterSpacing: -0.4)),
        const SizedBox(height: 4),
        Row(mainAxisSize: MainAxisSize.min, children: [
          _dot(col, size: 6),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(fontSize: 12, color: kTextSecondary)),
        ]),
      ]),
    );
  }

  Widget _ldot(Color color, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
    _dot(color),
    const SizedBox(width: 6),
    Text(label, style: const TextStyle(fontSize: 12, color: kTextSecondary)),
  ]);

  Widget _dot(Color color, {double size = 7}) => Container(
    width: size, height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );

  /// Card title (17 w600).
  Widget _cardTitle(String title) => Text(
    title,
    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.2),
  );

  /// Card title keyed to its chart series by a small colour dot.
  Widget _seriesTitle(String title, Color color) => Row(children: [
    _dot(color, size: 8),
    const SizedBox(width: 8),
    Flexible(child: Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.2),
    )),
  ]);

  /// Flat card with a hairline edge; tappable (with ripple + haptic) when
  /// [onTap] is given.
  // ── Bowling Statistics section (Today tab) ─────────────────────────────────
  Widget _bowlingStatsSection() {
    final stats = _bowlingStats;
    return _panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: _DatePickerField(
              label: 'Start Date',
              value: _bowlingFrom,
              formatted: _fmtLongDate(_bowlingFrom),
              onTap: () => _pickBowlingDate(isStart: true),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _DatePickerField(
              label: 'End Date',
              value: _bowlingTo,
              formatted: _fmtLongDate(_bowlingTo),
              onTap: () => _pickBowlingDate(isStart: false),
            ),
          ),
        ]),
        const SizedBox(height: 16),
        if (_bowlingLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Center(child: SizedBox(width: 20, height: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: kTextSecondary))),
          )
        else if (_bowlingError != null)
          Text(_bowlingError!, style: const TextStyle(color: kDanger, fontSize: 14))
        else ...[
          Row(children: [
            Expanded(child: _bowlingStatTile('Total Balls Bowled', '${stats?['totalBalls'] ?? 0}')),
            const SizedBox(width: 10),
            Expanded(child: _bowlingStatTile('Equivalent Overs', stats?['oversDisplay'] ?? '0.0')),
          ]),
          const SizedBox(height: 10),
          _bowlingStatTile('Bowling Sessions', '${stats?['sessionCount'] ?? 0}'),
          const SizedBox(height: 8),
          const Text(
            'Equivalent overs for training purposes only — practice deliveries here are not '
            'distinguished from legal match balls.',
            style: TextStyle(fontSize: 12, color: kTextMuted, height: 1.35),
          ),
        ],
      ]),
    );
  }

  Widget _bowlingStatTile(String label, String value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(color: kCardAlt, borderRadius: BorderRadius.circular(kRadiusSm)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(fontSize: 12, color: kTextSecondary)),
      const SizedBox(height: 2),
      Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: kTextPrimary)),
    ]),
  );

  Widget _panel({required Widget child, VoidCallback? onTap}) => Material(
    color: kCard,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(kRadius),
      side: const BorderSide(color: kBorder, width: 0.6),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap == null ? null : () { hapticSelect(); onTap(); },
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    ),
  );

  // ── Helpers ────────────────────────────────────────────────────────────────

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String _fmtLongDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')} ${_months[d.month - 1]} ${d.year}';

  Color _acwrColor(double v) {
    if (v <= 0)   return kTextMuted;
    if (v < 0.8)  return kInfo;
    if (v <= 1.3) return kSuccess;
    if (v <= 1.5) return kWarn;
    return kDanger;
  }

  String _acwrZone(double v) {
    if (v <= 0)   return 'No data';
    if (v < 0.8)  return 'Undertraining';
    if (v <= 1.3) return 'Sweet spot';
    if (v <= 1.5) return 'Caution';
    return 'Danger zone';
  }

  String _readinessLabel(double pct) {
    if (pct >= 0.70) return 'Peak ready';
    if (pct >= 0.50) return 'Good';
    if (pct >= 0.35) return 'Moderate';
    return 'Low';
  }

  String _ratingLabel(int v) {
    const labels = {1: 'Excellent', 2: 'Good', 3: 'Moderate', 4: 'Poor', 5: 'Very poor'};
    return labels[v] ?? 'Very poor';
  }
}

// ── Shared styles & widgets ───────────────────────────────────────────────────

/// Large figure (28 w700, tightened).
const TextStyle _kHeroValue = TextStyle(
  fontSize: 28, fontWeight: FontWeight.w700, color: kTextPrimary,
  letterSpacing: -0.8, height: 1.1, fontFeatures: _kTabular,
);

/// Small unit beside a large figure.
const TextStyle _kUnit = TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kTextSecondary);

/// Caption / field label.
const TextStyle _kLabel = TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kTextSecondary);

/// Chart axis / tick text.

/// Tabular figures so numbers line up.
const List<FontFeature> _kTabular = [FontFeature.tabularFigures()];

/// A tappable field that looks like a standard input but opens a date
/// picker instead of a keyboard — same visual language as the app's real
/// text fields (InputDecorationTheme), reused here rather than inventing a
/// new look for "this one is a date".
class _DatePickerField extends StatelessWidget {
  final String label;
  final DateTime value;
  final String formatted;
  final VoidCallback onTap;
  const _DatePickerField({
    required this.label,
    required this.value,
    required this.formatted,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(kRadiusSm),
      onTap: onTap,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: const Icon(Icons.calendar_today_outlined, size: 18, color: kTextSecondary),
        ),
        child: Text(formatted, style: const TextStyle(fontSize: 15, color: kTextPrimary)),
      ),
    );
  }
}

/// Status = a dot in the status colour + the word in neutral text.
class _StatusDot extends StatelessWidget {
  final Color color;
  final String label;

  /// Let the label shrink (ellipsis) — only when placed in a bounded slot.
  final bool flexible;
  const _StatusDot({required this.color, required this.label, this.flexible = false});

  @override
  Widget build(BuildContext context) {
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kTextPrimary),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7, height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        flexible ? Flexible(child: text) : text,
      ],
    );
  }
}

TextPainter _layoutText(String s, TextStyle style) =>
    TextPainter(text: TextSpan(text: s, style: style), textDirection: TextDirection.ltr)..layout();

const _kMonthsShort = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// Formats a WorkPoint/RecoveryPoint/SleepNight "dd/MM" label as an
/// unambiguous "DD Mon" (e.g. "20 Oct") — display-only, parses the existing
/// label rather than touching any date calculation.
String _shortDate(String ddMM) {
  final parts = ddMM.split('/');
  if (parts.length != 2) return ddMM;
  final day = parts[0];
  final month = int.tryParse(parts[1]);
  if (month == null || month < 1 || month > 12) return ddMM;
  return '$day ${_kMonthsShort[month - 1]}';
}

/// Hairline horizontal gridline.
final Paint _kGridPaint = Paint()..color = kBorder..strokeWidth = 0.6;

/// Draws a horizontal-ish dashed line from [a] to [b] — used for threshold
/// gridlines so they read as reference marks rather than data.
void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
  const dash = 4.0, gap = 3.0;
  final total = (b - a).distance;
  final dir = (b - a) / total;
  var covered = 0.0;
  while (covered < total) {
    final segEnd = min(covered + dash, total);
    canvas.drawLine(a + dir * covered, a + dir * segEnd, paint);
    covered += dash + gap;
  }
}

// ── Smooth-line helper ───────────────────────────────────────────────────────

/// Catmull-Rom → cubic Bézier smoothing: an open path threading every point in
/// [pts] with soft curves instead of straight segments. Needs at least 2 points.
Path _smoothLinePath(List<Offset> pts) {
  final path = Path()..moveTo(pts.first.dx, pts.first.dy);
  for (int i = 0; i < pts.length - 1; i++) {
    final p0 = i > 0 ? pts[i - 1] : pts[0];
    final p1 = pts[i], p2 = pts[i + 1];
    final p3 = i < pts.length - 2 ? pts[i + 2] : pts[pts.length - 1];
    final cp1 = Offset(p1.dx + (p2.dx - p0.dx) / 6, p1.dy + (p2.dy - p0.dy) / 6);
    final cp2 = Offset(p2.dx - (p3.dx - p1.dx) / 6, p2.dy - (p3.dy - p1.dy) / 6);
    path.cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, p2.dx, p2.dy);
  }
  return path;
}

// ── ACWR Sparkline (now interactive: tap a point to inspect it) ──────────────
// Higher-contrast axis/date text than the shared _kAxis (kTextSecondary, not
// kTextMuted — kTextMuted fails WCAG AA at this text size).
const TextStyle _kPerfAxis = TextStyle(color: kTextSecondary, fontSize: 11);

class _AcwrSparkChart extends StatefulWidget {
  final List<_WP> data;
  final Color color;
  const _AcwrSparkChart({required this.data, required this.color});

  @override
  State<_AcwrSparkChart> createState() => _AcwrSparkChartState();
}

class _AcwrSparkChartState extends State<_AcwrSparkChart> {
  int? _sel;

  @override
  Widget build(BuildContext context) {
    final n = widget.data.length;
    return SizedBox(
      height: 130,
      child: n < 2
          ? const SizedBox.shrink()
          : LayoutBuilder(builder: (context, constraints) {
              final w = constraints.maxWidth;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) {
                  final idx = (d.localPosition.dx / w * (n - 1)).round().clamp(0, n - 1);
                  hapticSelect();
                  setState(() => _sel = idx);
                },
                child: CustomPaint(
                  painter: _AcwrSparkPainter(data: widget.data, color: widget.color, selected: _sel),
                  size: Size(w, 130),
                ),
              );
            }),
    );
  }
}

class _AcwrSparkPainter extends CustomPainter {
  final List<_WP> data;
  final Color color;
  final int? selected;
  const _AcwrSparkPainter({required this.data, required this.color, this.selected});

  static const _tooltipH = 24.0, _dateLabelH = 16.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    final n = data.length;
    final w = size.width;
    final plotTop = _tooltipH, plotBottom = size.height - _dateLabelH;
    final h = plotBottom - plotTop;
    const vMin = 0.0, vMax = 2.0;
    double yAt(double v) => plotBottom - (h - 6) * ((v - vMin) / (vMax - vMin)) - 3;
    double xAt(int i) => i * w / (n - 1);

    // Zone bands — a faint flat wash per zone
    void band(double lo, double hi, Color c) =>
        canvas.drawRect(Rect.fromLTRB(0, yAt(hi), w, yAt(lo)), Paint()..color = c);
    band(1.5, 2.0, kDanger.withValues(alpha: 0.06));
    band(1.3, 1.5, kWarn.withValues(alpha: 0.06));
    band(0.8, 1.3, kSuccess.withValues(alpha: 0.06));
    band(0.0, 0.8, kInfo.withValues(alpha: 0.05));

    // Threshold lines — dashed, colour-matched to the zone they bound.
    const thresholds = [(0.8, kInfo), (1.3, kWarn), (1.5, kDanger)];
    for (final (v, c) in thresholds) {
      _drawDashedLine(canvas, Offset(0, yAt(v)), Offset(w, yAt(v)),
          Paint()..color = c.withValues(alpha: 0.5)..strokeWidth = 0.8);
    }

    final vals = data.map((p) => p.acwr.clamp(vMin, vMax)).toList();
    final pts  = List.generate(n, (i) => Offset(xAt(i), yAt(vals[i])));

    // Solid stroke only — no area fill, matching the Home screen's chart
    // language (flat surfaces, no gradients/washes under the line).
    canvas.drawPath(
      _smoothLinePath(pts),
      Paint()
        ..color = color..strokeWidth = 2
        ..style = PaintingStyle.stroke..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round,
    );

    // Value tags for all three boundaries. Alternating left/right keeps 1.3
    // and 1.5 (close together) from overlapping. Drawn last, each on an
    // opaque chip, so they stay legible over the bands and the curve.
    for (final (i, (v, _)) in thresholds.indexed) {
      final onLeft = i.isEven;
      final tp = _layoutText(v.toStringAsFixed(1), _kPerfAxis);
      final boxW = tp.width + 6;
      final top = (yAt(v) - tp.height / 2).clamp(plotTop, plotBottom - tp.height);
      final left = onLeft ? 2.0 : w - boxW - 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, boxW, tp.height), const Radius.circular(3)),
        Paint()..color = kCard.withValues(alpha: 0.94),
      );
      tp.paint(canvas, Offset(left + 3, top));
    }

    // Date axis — sparse, same convention as the load/exertion chart.
    final step = (n / 5).ceil().clamp(1, n);
    for (int i = 0; i < n; i += step) {
      final tp = _layoutText(data[i].d.split('/')[0], _kPerfAxis);
      tp.paint(canvas, Offset((xAt(i) - tp.width / 2).clamp(0.0, w - tp.width), size.height - _dateLabelH + 2));
    }

    // Every point: small ring so the series reads as discrete days, not just
    // a continuous line; the last/selected point gets a filled marker.
    for (int i = 0; i < n; i++) {
      if (i == n - 1 || i == selected) continue;
      canvas.drawCircle(pts[i], 2.2, Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 1.2);
    }
    canvas.drawCircle(pts.last, 5.5, Paint()..color = kCard);
    canvas.drawCircle(pts.last, 4.0, Paint()..color = color);

    // Selected-point tooltip, clamped against this chart's own canvas size —
    // there is no horizontal scroller here, so canvas size == visible size,
    // which is what keeps this tooltip from ever landing off-screen.
    final sel = selected;
    if (sel != null && sel != n - 1) {
      canvas.drawCircle(pts[sel], 5.5, Paint()..color = kCard);
      canvas.drawCircle(pts[sel], 4.0, Paint()..color = color);
    }
    if (sel != null) {
      final p = data[sel];
      final label = '${p.d} · ${p.acwr.toStringAsFixed(2)}';
      final tp = _layoutText(label, const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextPrimary));
      const double hPad = 7.0, vPad = 4.0;
      final double bw = tp.width + hPad * 2;
      final double bh = tp.height + vPad * 2;
      final double bx = (xAt(sel) - bw / 2).clamp(0.0, max(0.0, w - bw));
      final rrect = RRect.fromRectAndRadius(Rect.fromLTWH(bx, 0.0, bw, bh), const Radius.circular(7));
      canvas.drawRRect(rrect, Paint()..color = kSurface);
      canvas.drawRRect(rrect, Paint()..color = kBorderBright..style = PaintingStyle.stroke..strokeWidth = 0.6);
      tp.paint(canvas, Offset(bx + hPad, vPad));
    }
  }

  @override
  bool shouldRepaint(_AcwrSparkPainter old) =>
      old.data != data || old.color != color || old.selected != selected;
}

// ── Metric Bars Painter ───────────────────────────────────────────────────────

/// Height a score of 1 draws at, as a fraction of the tallest bar.
const double _kMinBar = 0.12;

class _MetricBarsPainter extends CustomPainter {
  final List<int> values;
  final List<String> labels;
  final Color color;
  const _MetricBarsPainter({required this.values, required this.labels, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    if (n == 0) return;
    final slotW = size.width / n;
    // Room above the bars for the value labels and below for the day labels.
    const topPad = 13.0, bottomPad = 17.0;
    final maxBarH = size.height - topPad - bottomPad;
    final baseY   = topPad + maxBarH;

    canvas.drawLine(Offset(0, baseY), Offset(size.width, baseY), _kGridPaint);

    for (int i = 0; i < n; i++) {
      final isLast  = i == n - 1;
      // Bar length tracks the raw 1–5 score, so 5 draws longest and 1 shortest.
      // Height therefore reads as severity, not quality — on these metrics a
      // taller bar is a worse day.
      //
      // The scale is stretched to 0.12–1.0 rather than the natural v/5 (0.2–1.0)
      // so the mid-range scores that dominate real logs separate a little more.
      // It stays a fixed mapping, not a per-panel normalisation, so bar heights
      // remain comparable across metrics and athletes.
      final severity = _kMinBar +
          (values[i].clamp(1, 5) - 1) / 4.0 * (1.0 - _kMinBar);
      final barH    = maxBarH * severity;
      // Narrow bars: at 0.62 of the slot they came out wider than they were
      // tall, so height differences read as noise next to the block of colour.
      final barW    = slotW * 0.36;
      final x       = i * slotW + (slotW - barW) / 2;
      final y       = baseY - barH;

      canvas.drawRRect(
        RRect.fromRectAndCorners(Rect.fromLTWH(x, y, barW, barH),
            topLeft: const Radius.circular(3), topRight: const Radius.circular(3)),
        Paint()..color = color.withValues(alpha: isLast ? 1.0 : 0.40),
      );

      // Value above bar
      final tv = _layoutText('${values[i]}', TextStyle(
        color: isLast ? kTextPrimary : kTextSecondary,
        fontSize: 11,
        fontWeight: isLast ? FontWeight.w600 : FontWeight.w400,
      ));
      tv.paint(canvas, Offset(i * slotW + slotW / 2 - tv.width / 2, max(0, y - 3 - tv.height)));

      // Day label — pre-formatted by the caller (bare day number, or "DD
      // Mon" at a month boundary so the week never reads ambiguously).
      final td = _layoutText(labels[i], _kPerfAxis);
      td.paint(canvas, Offset((i * slotW + slotW / 2 - td.width / 2).clamp(0.0, size.width - td.width), baseY + 5));
    }
  }

  @override
  bool shouldRepaint(_MetricBarsPainter old) => old.values != values || old.color != color;
}

// ── Cumulative Score Chart (interactive: tap a point to inspect it) ──────────

class _CumulativeScoreChart extends StatefulWidget {
  final List<int> totals;
  final List<String> dates;
  const _CumulativeScoreChart({required this.totals, required this.dates});

  @override
  State<_CumulativeScoreChart> createState() => _CumulativeScoreChartState();
}

class _CumulativeScoreChartState extends State<_CumulativeScoreChart> {
  int? _sel;
  static const _lPad = 24.0;

  @override
  Widget build(BuildContext context) {
    final n = widget.totals.length;
    return SizedBox(
      height: 150,
      child: n < 2
          ? const SizedBox.shrink()
          : LayoutBuilder(builder: (context, constraints) {
              final w = constraints.maxWidth;
              final chartW = w - _lPad;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) {
                  final lx = d.localPosition.dx - _lPad;
                  if (lx < 0) return;
                  final idx = (lx / chartW * (n - 1)).round().clamp(0, n - 1);
                  hapticSelect();
                  setState(() => _sel = idx);
                },
                child: CustomPaint(
                  painter: _CumulativeScorePainter(totals: widget.totals, dates: widget.dates, selected: _sel),
                  size: Size(w, 150),
                ),
              );
            }),
    );
  }
}

class _CumulativeScorePainter extends CustomPainter {
  final List<int> totals;
  final List<String> dates;
  final int? selected;
  const _CumulativeScorePainter({required this.totals, required this.dates, this.selected});

  static const _tooltipH = 24.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (totals.length < 2) return;
    final n = totals.length;
    const bPad = 20.0, lPad = 24.0;
    final tPad = _tooltipH;
    final chartH = size.height - bPad - tPad;
    final chartW = size.width - lPad;
    const vMin = 4.0, vMax = 20.0;

    double yAt(double v) => tPad + chartH * (1 - (v - vMin) / (vMax - vMin));
    double xAt(int i) => lPad + chartW * i / (n - 1);

    // Zone bands — a faint flat wash per zone
    canvas.drawRect(Rect.fromLTRB(lPad, yAt(8), size.width, yAt(4)),
        Paint()..color = kSuccess.withValues(alpha: 0.05));
    canvas.drawRect(Rect.fromLTRB(lPad, yAt(13), size.width, yAt(8)),
        Paint()..color = kWarn.withValues(alpha: 0.05));
    canvas.drawRect(Rect.fromLTRB(lPad, yAt(20), size.width, yAt(13)),
        Paint()..color = kDanger.withValues(alpha: 0.05));

    // Baseline
    canvas.drawLine(Offset(lPad, yAt(vMin)), Offset(size.width, yAt(vMin)), _kGridPaint);

    // Reference lines at 8 and 13 (PDF requirement), labelled on the axis
    for (final (v, c) in [(8.0, kSuccess), (13.0, kDanger)]) {
      final y = yAt(v);
      _drawDashedLine(canvas, Offset(lPad, y), Offset(size.width, y),
          Paint()..color = c.withValues(alpha: 0.5)..strokeWidth = 0.8);
      final tp = _layoutText(v.toStringAsFixed(0), _kPerfAxis);
      tp.paint(canvas, Offset(lPad - 6 - tp.width, y - tp.height / 2));
    }

    final pts = List.generate(n, (i) => Offset(xAt(i), yAt(totals[i].toDouble())));

    // Smooth line
    canvas.drawPath(_smoothLinePath(pts), Paint()
      ..color = kViolet..strokeWidth = 2
      ..style = PaintingStyle.stroke..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);

    // Dots, coloured by zone; the latest one larger, ringed in the card colour
    for (int i = 0; i < n; i++) {
      final v = totals[i];
      final c = v <= 8 ? kAccent : v <= 13 ? kWarn : kDanger;
      if (i == n - 1 || i == selected) canvas.drawCircle(pts[i], 5.5, Paint()..color = kCard);
      canvas.drawCircle(pts[i], (i == n - 1 || i == selected) ? 4.0 : 2.6, Paint()..color = c);
    }

    // Date labels — "DD Mon" needs more room per label than a bare day
    // number did, so fewer are drawn than before to avoid them touching.
    final step = max(1, (n / 4).ceil());
    for (int i = 0; i < n; i += step) {
      final tp = _layoutText(_shortDate(dates[i]), _kPerfAxis);
      tp.paint(canvas, Offset((xAt(i) - tp.width / 2).clamp(0.0, size.width - tp.width), size.height - bPad + 5));
    }
    if ((n - 1) % step != 0) {
      final tp = _layoutText(_shortDate(dates[n - 1]), _kPerfAxis);
      tp.paint(canvas, Offset((xAt(n - 1) - tp.width / 2).clamp(0.0, size.width - tp.width), size.height - bPad + 5));
    }

    // Selected-point tooltip — clamped against this canvas's own size; there
    // is no horizontal scroller here, so that is always the visible viewport.
    final sel = selected;
    if (sel != null) {
      final label = '${_shortDate(dates[sel])} · ${totals[sel]}/20';
      final tp = _layoutText(label, const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextPrimary));
      const hPad = 7.0, vPad = 4.0;
      final double bw = tp.width + hPad * 2;
      final double bh = tp.height + vPad * 2;
      final double bx = (xAt(sel) - bw / 2).clamp(0.0, max(0.0, size.width - bw));
      final rrect = RRect.fromRectAndRadius(Rect.fromLTWH(bx, 0.0, bw, bh), const Radius.circular(7));
      canvas.drawRRect(rrect, Paint()..color = kSurface);
      canvas.drawRRect(rrect, Paint()..color = kBorderBright..style = PaintingStyle.stroke..strokeWidth = 0.6);
      tp.paint(canvas, Offset(bx + hPad, vPad));
    }
  }

  @override
  bool shouldRepaint(_CumulativeScorePainter old) => old.totals != totals || old.selected != selected;
}
