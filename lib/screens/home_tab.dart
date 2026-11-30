import 'dart:math';
import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../widgets/common_widgets.dart';
import '../services/dashboard_metrics.dart';
import 'notifications_page.dart';
import 'player_stats_screen.dart';
// Navigation target only — LoadTarget/CombinedLoadTarget come from the
// dashboard_metrics service.
import 'workload_monitor_screen.dart' show WorkloadMonitorScreen;
import '../services/entitlements.dart';
import '../widgets/feature_gate.dart';
import '../api_service.dart';
import '../models/calorie_calculation.dart';
import '../models/preparation_calendar_entry.dart';
import '../services/preparation_calendar.dart' show PrepFormat;
import 'calorie_calculator_screen.dart';
import 'preparation_calendar_screen.dart';

class HomeTab extends StatefulWidget {
  final String  name;
  final String  email;
  final String? photoUrl;
  final VoidCallback onLogout;

  /// Switches the shell to the Profile tab. Required rather than optional so a
  /// caller cannot silently leave the avatar inert.
  final VoidCallback onOpenProfile;

  const HomeTab({
    super.key,
    required this.name,
    required this.email,
    required this.onOpenProfile,
    required this.photoUrl,
    required this.onLogout,
  });

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  // Null while AthleteMetricsService.load() is in flight; the body shows a
  // progress indicator until both are populated together in one setState.
  AthleteMetrics? _metrics;
  HomeMetrics?    _home;

  @override
  void initState() {
    super.initState();
    _loadMetrics();
    // The Home tab is kept alive in an IndexedStack rather than rebuilt on
    // tab switch, so without this it would only pick up a just-logged
    // session on the next app relaunch — this makes the tracks update the
    // moment a training/wellness log screen saves.
    AthleteMetricsService.revision.addListener(_loadMetrics);
  }

  @override
  void dispose() {
    AthleteMetricsService.revision.removeListener(_loadMetrics);
    super.dispose();
  }

  Future<void> _loadMetrics() async {
    AthleteMetrics m;
    try {
      // The signed-in athlete's real sessions (JWT-authenticated, cached).
      m = await AthleteMetricsService.load();
    } catch (_) {
      // Network/auth failure — render the empty-state layout rather than spin
      // forever; a tab revisit or pull elsewhere will retry via the cache.
      m = AthleteMetrics.empty;
    }
    if (!mounted) return;
    setState(() {
      _metrics = m;
      _home    = m.homeMetrics();
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final metrics = _metrics;
    final home    = _home;
    final first   = widget.name.trim().split(RegExp(r'\s+')).first;

    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: kAccent,
          backgroundColor: kCard,
          onRefresh: _loadMetrics,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
            slivers: [
              // ── Header ────────────────────────────────────────────────────
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(kGutter, 12, 12, 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_fmtDate(now), style: const TextStyle(fontSize: 14, color: kTextSecondary, fontWeight: FontWeight.w500)),
                            const SizedBox(height: 2),
                            Semantics(
                              header: true,
                              child: Text(
                                first.isEmpty ? 'Today' : '${_greeting(now)}, $first',
                                style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.6, height: 1.15),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.notifications_none_rounded, size: 24, color: kTextPrimary),
                        tooltip: 'Notifications',
                        onPressed: () => Navigator.push(context, _route(const NotificationsPage())),
                      ),
                      Semantics(
                        button: true,
                        label: 'Profile',
                        child: InkResponse(
                          onTap: widget.onOpenProfile,
                          radius: 26,
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: AvatarWidget(name: widget.name, photoUrl: widget.photoUrl, radius: 17),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(kGutter, 10, kGutter, 0),
                  child: home == null || metrics == null
                      ? const SizedBox(height: 180, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
                      : HomeBody(home: home, metrics: metrics),
                ),
              ),

              // Trailing space so the last card clears the bottom nav bar.
              const SliverToBoxAdapter(child: SizedBox(height: 22)),
            ],
          ),
        ),
      ),
    );
  }

  String _greeting(DateTime d) => d.hour < 12 ? 'Good morning' : d.hour < 17 ? 'Good afternoon' : 'Good evening';

  String _fmtDate(DateTime d) {
    const months = ['January','February','March','April','May','June','July','August','September','October','November','December'];
    const days   = ['Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'];
    return '${days[d.weekday - 1]} ${d.day} ${months[d.month - 1]}';
  }

  Route _route(Widget screen) => MaterialPageRoute(builder: (_) => screen);
}

// ── Home body ─────────────────────────────────────────────────────────────────
// Readiness headline → Precision Tracks (Performance/Recovery/Exertion) →
// optional empty-state hint → data-driven daily insight → tomorrow's load
// target → 7-day ACWR trend. Every number here comes from AthleteMetrics —
// nothing illustrative.

// Public (not underscored) solely so widget tests can pump it directly with
// synthetic AthleteMetrics/HomeMetrics — HomeTab itself always loads real
// data, this class carries no other change in behaviour or visibility.
class HomeBody extends StatelessWidget {
  final HomeMetrics home;
  final AthleteMetrics metrics;
  const HomeBody({super.key, required this.home, required this.metrics});

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final yesterday = today.subtract(const Duration(days: 1));
    final yWork = _dayPoint(metrics.total, yesterday);
    final yRecovery = _dayRecovery(metrics.recovery, yesterday);

    final yesterdayRecoveryPct = yRecovery?.readinessPct;
    final yesterdayPerformancePct = (yRecovery != null && yWork != null)
        ? dailyPerformancePct(yRecovery.readinessPct, yWork.exertion)
        : null;
    final yesterdayExertionDisplay =
        yWork == null ? null : (yWork.load <= 0 ? 0.0 : yWork.exertion);

    final target = metrics.loadTargets().total;
    final insight = _dailyInsight(home, target, yesterdayRecoveryPct, yesterdayPerformancePct);

    final acwrPoints = metrics.total.length >= 2
        ? metrics.total.sublist(max(0, metrics.total.length - 8))
        : const <WorkPoint>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── Today's readiness ─────────────────────────────────────────────
        Semantics(
          header: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(2, 2, 2, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  metrics.hasRecoveryData ? (home.recoveryPct * 100).round().toString() : '–',
                  style: const TextStyle(fontSize: 48, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -1.5, height: 1),
                ),
                const SizedBox(height: 4),
                const Text("TODAY'S READINESS", style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: kTextSecondary, letterSpacing: 1.3)),
                if (metrics.hasRecoveryData) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(color: kCardAlt, borderRadius: BorderRadius.circular(kRadiusSm)),
                    child: Text(
                      _readinessLabel(_avgReadiness(metrics.recovery)),
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: kTextPrimary),
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 8),
                  const Text(
                    "Log today's wellness check-in to see your readiness.",
                    style: TextStyle(fontSize: 13, color: kTextSecondary),
                  ),
                ],
              ],
            ),
          ),
        ),

        const SizedBox(height: 18),

        // ── Precision tracks ──────────────────────────────────────────────
        _Panel(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: Column(
            children: [
              _TrackRow(
                label: 'Performance',
                value: (home.performancePct * 100).round().toString(),
                unit: '%',
                progress: home.performancePct,
                yesterdayProgress: yesterdayPerformancePct,
                color: kSleep,
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PlayerStatsScreen(initialTab: 0))),
              ),
              const Divider(height: 0.6, color: kBorder),
              _TrackRow(
                label: 'Recovery',
                value: (home.recoveryPct * 100).round().toString(),
                unit: '%',
                progress: home.recoveryPct,
                yesterdayProgress: yesterdayRecoveryPct,
                color: kAccent,
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PlayerStatsScreen(initialTab: 1))),
              ),
              const Divider(height: 0.6, color: kBorder),
              _TrackRow(
                label: 'Exertion',
                value: home.todayExertion.toStringAsFixed(1),
                unit: '/10',
                progress: (home.todayExertion / 10).clamp(0.0, 1.0),
                yesterdayProgress: yesterdayExertionDisplay == null ? null : (yesterdayExertionDisplay / 10).clamp(0.0, 1.0),
                color: kExertion,
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PlayerStatsScreen(initialTab: 2))),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 2),
          child: Text('Solid mark = today · hollow mark = yesterday', style: TextStyle(fontSize: 11, color: kTextSecondary)),
        ),

        if (!metrics.hasData) ...[
          const SizedBox(height: 14),
          const Text(
            'Log a training session to see your numbers here.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: kTextSecondary),
          ),
        ],

        // ── Daily insight ──────────────────────────────────────────────────
        if (insight != null) ...[
          const SizedBox(height: 12),
          _Panel(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.info_outline_rounded, size: 16, color: kTextSecondary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(insight, style: const TextStyle(fontSize: 13.5, color: kTextPrimary, height: 1.35, fontWeight: FontWeight.w500)),
                ),
              ],
            ),
          ),
        ],

        // ── Tomorrow's load target ─────────────────────────────────────────
        if (metrics.hasLoadData) ...[
          const SizedBox(height: 12),
          _LoadTargetCard(
            target: metrics.loadTargets(),
            onTap: () => FeatureGate.push(context,
                FeatureKeys.workloadMonitoring,
                () => const WorkloadMonitorScreen()),
          ),
        ],

        // ── 7-day ACWR trend ───────────────────────────────────────────────
        if (metrics.hasLoadData && acwrPoints.length >= 2) ...[
          const SizedBox(height: 12),
          _AcwrTrendCard(
            points: acwrPoints,
            onViewDetails: () => FeatureGate.push(context,
                FeatureKeys.workloadMonitoring,
                () => const WorkloadMonitorScreen()),
          ),
        ],

        // ── Calorie Calculator / Preparation Calendar ───────────────────────
        const SizedBox(height: 12),
        const _CalorieCalculatorCard(),
        const SizedBox(height: 12),
        const _PreparationCalendarCard(),
      ],
    );
  }
}

// ── Calorie Calculator card ───────────────────────────────────────────────
// Shows the latest saved daily calorie requirement + when it was saved, or
// an empty state if nothing has been saved yet. Always navigates to the
// full calculator either way.
class _CalorieCalculatorCard extends StatefulWidget {
  const _CalorieCalculatorCard();

  @override
  State<_CalorieCalculatorCard> createState() => _CalorieCalculatorCardState();
}

class _CalorieCalculatorCardState extends State<_CalorieCalculatorCard> {
  CalorieCalculation? _latest;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final history = await ApiService.fetchCalorieCalculationHistory(limit: 1);
      if (!mounted) return;
      setState(() { _latest = history.isEmpty ? null : history.first; _loading = false; });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false); // falls back to the empty state — not worth surfacing an error on the Home card
    }
  }

  @override
  Widget build(BuildContext context) {
    final latest = _latest;
    return _Panel(
      padding: const EdgeInsets.all(16),
      onTap: () async {
        await Navigator.push(context, MaterialPageRoute(builder: (_) => const CalorieCalculatorScreen()));
        _load(); // a Save on the calculator screen should be reflected here on return
      },
      child: Row(
        children: [
          const Icon(Icons.local_fire_department_rounded, size: 22, color: kOrange),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Calorie Calculator', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary)),
                const SizedBox(height: 3),
                if (_loading)
                  const Text('Loading…', style: TextStyle(fontSize: 13, color: kTextSecondary))
                else if (latest == null)
                  const Text('Not calculated yet', style: TextStyle(fontSize: 13, color: kTextSecondary))
                else
                  Text(
                    '${latest.calorieRequirement.toStringAsFixed(0)} kcal/day · updated ${_fmtShortDate(latest.savedAt)}',
                    style: const TextStyle(fontSize: 13, color: kTextSecondary),
                  ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right_rounded, color: kTextMuted, size: 20),
        ],
      ),
    );
  }
}

// ── Preparation Calendar card ─────────────────────────────────────────────
// Shows the MOST RECENTLY SAVED format's week/weeks-remaining/protocol/
// tournament start date — Days and T20 are independent series, so "latest"
// is computed per-format (fetched separately) and the newer of the two is
// what's shown here.
class _PreparationCalendarCard extends StatefulWidget {
  const _PreparationCalendarCard();

  @override
  State<_PreparationCalendarCard> createState() => _PreparationCalendarCardState();
}

class _PreparationCalendarCardState extends State<_PreparationCalendarCard> {
  PreparationCalendarEntry? _latest;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        ApiService.fetchPreparationCalendarHistory(format: PrepFormat.days, limit: 1),
        ApiService.fetchPreparationCalendarHistory(format: PrepFormat.t20, limit: 1),
      ]);
      if (!mounted) return;
      final days = results[0].isEmpty ? null : results[0].first;
      final t20 = results[1].isEmpty ? null : results[1].first;
      PreparationCalendarEntry? latest;
      if (days != null && t20 != null) {
        latest = days.savedAt.isAfter(t20.savedAt) ? days : t20;
      } else {
        latest = days ?? t20;
      }
      setState(() { _latest = latest; _loading = false; });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final latest = _latest;
    return _Panel(
      padding: const EdgeInsets.all(16),
      onTap: () async {
        await Navigator.push(context, MaterialPageRoute(builder: (_) => const PreparationCalendarScreen()));
        _load();
      },
      child: Row(
        children: [
          const Icon(Icons.event_note_rounded, size: 22, color: kSky),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Preparation Calendar', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary)),
                const SizedBox(height: 3),
                if (_loading)
                  const Text('Loading…', style: TextStyle(fontSize: 13, color: kTextSecondary))
                else if (latest == null)
                  const Text('Not saved yet', style: TextStyle(fontSize: 13, color: kTextSecondary))
                else
                  Text(
                    '${latest.format == PrepFormat.t20 ? 'T20' : 'Days'} · Wk ${latest.week} · '
                    '${latest.weeksForPreparation.toStringAsFixed(1)}w to ${_fmtShortDate(latest.tournamentStart)} · ${latest.protocol}',
                    style: const TextStyle(fontSize: 13, color: kTextSecondary),
                  ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right_rounded, color: kTextMuted, size: 20),
        ],
      ),
    );
  }
}

String _fmtShortDate(DateTime d) {
  const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  return '${months[d.month - 1]} ${d.day}';
}

/// Same thresholds the Recovery tab uses for its "Readiness score" card —
/// kept in sync deliberately rather than inventing a new banding here.
String _readinessLabel(double pct) {
  if (pct >= 0.70) return 'Peak ready';
  if (pct >= 0.50) return 'Good';
  if (pct >= 0.35) return 'Moderate';
  return 'Low';
}

/// 7-day average readiness (or fewer if less history exists yet) — the same
/// window the Recovery tab's readiness-score card averages over.
double _avgReadiness(List<RecoveryPoint> recovery) {
  if (recovery.isEmpty) return 0.0;
  final n = min(7, recovery.length);
  final slice = recovery.sublist(recovery.length - n);
  final sum = slice.fold<double>(0, (s, r) => s + r.readinessPct);
  return sum / n;
}

bool _isSameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

WorkPoint? _dayPoint(List<WorkPoint> series, DateTime day) {
  for (final p in series.reversed) {
    if (_isSameDay(p.date, day)) return p;
  }
  return null;
}

RecoveryPoint? _dayRecovery(List<RecoveryPoint> list, DateTime day) {
  for (final r in list.reversed) {
    if (_isSameDay(r.date, day)) return r;
  }
  return null;
}

/// A short, factual read of today vs. yesterday plus tomorrow's already-
/// computed load band — no thresholds or conclusions beyond what the app
/// already calculates elsewhere.
String? _dailyInsight(HomeMetrics home, LoadTarget total, double? yRecoveryPct, double? yPerformancePct) {
  String? clause;
  if (yRecoveryPct != null && yPerformancePct != null) {
    final rDelta = ((home.recoveryPct - yRecoveryPct) * 100).round();
    final pDelta = ((home.performancePct - yPerformancePct) * 100).round();
    final rPart = rDelta.abs() < 2
        ? 'Recovery is holding steady'
        : 'Recovery is ${rDelta.abs()}% ${rDelta < 0 ? 'down' : 'up'} from yesterday';
    final pPart = pDelta.abs() < 2 ? 'performance is steady' : 'performance is ${pDelta < 0 ? 'down' : 'up'} ${pDelta.abs()}%';
    clause = '$rPart while $pPart.';
  } else if (yRecoveryPct != null) {
    final rDelta = ((home.recoveryPct - yRecoveryPct) * 100).round();
    clause = rDelta.abs() < 2
        ? 'Recovery is holding steady.'
        : 'Recovery is ${rDelta.abs()}% ${rDelta < 0 ? 'down' : 'up'} from yesterday.';
  }
  if (total.chronic <= 0) return clause;
  final band = "Tomorrow's target stays ${total.low.round()}–${total.high.round()} AU.";
  return clause == null ? band : '$clause $band';
}

// ── Panel ─────────────────────────────────────────────────────────────────────

class _Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  const _Panel({required this.child, this.padding = const EdgeInsets.all(18), this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius),
        side: const BorderSide(color: kBorder, width: 0.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap == null ? null : () { hapticSelect(); onTap!(); },
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

// ── Precision track row ───────────────────────────────────────────────────────
// A horizontal ruler replacing the old rings: a flat track, today's value as a
// solid marker, yesterday's as a hollow "ghost" marker, and a shape-only trend
// arrow (never color-only, so it still reads for colour-blind users).

class _TrackRow extends StatelessWidget {
  final String label, value, unit;
  final double progress;
  final double? yesterdayProgress;
  final Color color;
  final VoidCallback onTap;

  const _TrackRow({
    required this.label,
    required this.value,
    required this.unit,
    required this.progress,
    required this.yesterdayProgress,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = progress.clamp(0.0, 1.0);
    bool? up;
    if (yesterdayProgress != null) {
      final d = p - yesterdayProgress!.clamp(0.0, 1.0);
      if (d.abs() >= 0.005) up = d > 0;
    }
    final trendDesc = yesterdayProgress == null ? '' : ', ${up == null ? 'steady' : up ? 'up' : 'down'} from yesterday';

    return Semantics(
      button: true,
      label: '$label $value$unit$trendDesc. Opens details.',
      excludeSemantics: true,
      child: InkWell(
        onTap: () { hapticSelect(); onTap(); },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 11),
          child: Row(
            children: [
              SizedBox(
                width: 86,
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kTextSecondary)),
              ),
              Expanded(
                child: SizedBox(
                  height: 22,
                  child: CustomPaint(
                    painter: _TrackPainter(progress: p, ghost: yesterdayProgress?.clamp(0.0, 1.0), color: color),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: value, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.4)),
                  TextSpan(text: unit, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: kTextSecondary)),
                ]),
              ),
              const SizedBox(width: 6),
              SizedBox(width: 12, height: 12, child: up == null ? null : _TrendArrow(up: up)),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrackPainter extends CustomPainter {
  final double progress;
  final double? ghost;
  final Color color;
  const _TrackPainter({required this.progress, required this.ghost, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final midY = size.height / 2;

    canvas.drawLine(
      Offset(0, midY),
      Offset(size.width, midY),
      Paint()..color = kBorderBright..strokeWidth = 3..strokeCap = StrokeCap.round,
    );

    final tickPaint = Paint()..color = kBorder..strokeWidth = 2;
    for (final f in [0.0, 0.5, 1.0]) {
      final x = size.width * f;
      canvas.drawLine(Offset(x, midY - 4), Offset(x, midY + 4), tickPaint);
    }

    if (progress > 0) {
      canvas.drawLine(
        Offset(0, midY),
        Offset(size.width * progress, midY),
        Paint()..color = color..strokeWidth = 3..strokeCap = StrokeCap.round,
      );
    }

    final g = ghost;
    if (g != null) {
      final gx = size.width * g;
      canvas.drawCircle(Offset(gx, midY), 4, Paint()..color = kCard);
      canvas.drawCircle(Offset(gx, midY), 4, Paint()..color = kTextSecondary..style = PaintingStyle.stroke..strokeWidth = 1.4);
    }

    final tx = size.width * progress;
    canvas.drawCircle(Offset(tx, midY), 4.5, Paint()..color = color);
    canvas.drawCircle(Offset(tx, midY), 4.5, Paint()..color = kCard..style = PaintingStyle.stroke..strokeWidth = 1.2);
  }

  @override
  bool shouldRepaint(covariant _TrackPainter old) =>
      old.progress != progress || old.ghost != ghost || old.color != color;
}

/// Small filled triangle — shape (not just colour) carries the trend
/// direction so it still reads correctly for colour-blind users.
class _TrendArrow extends StatelessWidget {
  final bool up;
  const _TrendArrow({required this.up});

  @override
  Widget build(BuildContext context) => CustomPaint(size: const Size(10, 10), painter: _TrendArrowPainter(up: up));
}

class _TrendArrowPainter extends CustomPainter {
  final bool up;
  const _TrendArrowPainter({required this.up});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = kTextSecondary;
    final path = Path();
    if (up) {
      path
        ..moveTo(size.width / 2, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height);
    } else {
      path
        ..moveTo(size.width / 2, size.height)
        ..lineTo(size.width, 0)
        ..lineTo(0, 0);
    }
    path.close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _TrendArrowPainter old) => old.up != up;
}

// ── Tomorrow's Load Target ────────────────────────────────────────────────────

class _LoadTargetCard extends StatelessWidget {
  final CombinedLoadTarget target;
  final VoidCallback onTap;
  const _LoadTargetCard({required this.target, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final t    = target;
    final hero = t.total;
    return Semantics(
      button: true,
      label: "Tomorrow's load target ${hero.low.round()} to ${hero.high.round()}. Opens workload monitor.",
      child: _Panel(
        onTap: onTap,
        padding: const EdgeInsets.fromLTRB(18, 16, 14, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(children: [
              Expanded(
                child: Text("Tomorrow's load target",
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: kTextSecondary)),
              ),
              Icon(Icons.chevron_right_rounded, size: 20, color: kTextMuted),
            ]),
            const SizedBox(height: 8),
            Text.rich(TextSpan(children: [
              TextSpan(
                text: '${hero.low.round()}–${hero.high.round()}',
                style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w700, letterSpacing: -1, color: kTextPrimary, height: 1.05),
              ),
              const TextSpan(text: '  AU', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: kTextSecondary)),
            ])),
            const SizedBox(height: 4),
            Text(
              '80–130% of your chronic load (${hero.chronic.toStringAsFixed(0)})',
              style: const TextStyle(fontSize: 13, color: kTextSecondary),
            ),
            if (t.parts.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Divider(height: 0.6),
              const SizedBox(height: 12),
              Row(
                children: [
                  for (int i = 0; i < t.parts.length; i++) ...[
                    if (i > 0) const SizedBox(width: 16),
                    Expanded(child: _LoadTargetChip(target: t.parts[i])),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LoadTargetChip extends StatelessWidget {
  final LoadTarget target;
  const _LoadTargetChip({required this.target});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: target.color, shape: BoxShape.circle)),
          const SizedBox(width: 7),
          Expanded(
            child: Text(target.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: kTextSecondary, fontWeight: FontWeight.w500)),
          ),
        ]),
        const SizedBox(height: 4),
        Text(
          '${target.low.round()}–${target.high.round()}',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, letterSpacing: -0.4, color: kTextPrimary),
        ),
      ],
    );
  }
}

// ── 7-day ACWR trend ───────────────────────────────────────────────────────────
// Compact, non-scrolling (7-8 points always fit the screen width, so there is
// no horizontal scroller to desync the tooltip's clamp bounds from the
// visible viewport — the bug that clipped tooltips on the full stats chart).
// Zone thresholds (0.8 / 1.3 / 1.5) and colours match _acwrColor/_acwrZone on
// the Recovery tab and Workload Monitor — not re-derived here.

class _AcwrTrendCard extends StatefulWidget {
  final List<WorkPoint> points; // oldest → newest, already sliced to ≤8
  final VoidCallback onViewDetails;
  const _AcwrTrendCard({required this.points, required this.onViewDetails});

  @override
  State<_AcwrTrendCard> createState() => _AcwrTrendCardState();
}

class _AcwrTrendCardState extends State<_AcwrTrendCard> {
  int? _sel;

  @override
  Widget build(BuildContext context) {
    final pts = widget.points;
    final sel = (_sel ?? pts.length - 1).clamp(0, pts.length - 1);
    final delta = pts.last.acwr - pts.first.acwr;

    return _Panel(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('7-DAY ACWR TREND', maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 1.1, color: kTextSecondary)),
              ),
              const SizedBox(width: 8),
              _TrendArrow(up: delta >= 0),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  '${delta >= 0 ? '+' : ''}${delta.toStringAsFixed(2)} vs ${pts.length - 1}d ago',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextSecondary),
                ),
              ),
              InkWell(
                onTap: widget.onViewDetails,
                borderRadius: BorderRadius.circular(10),
                child: const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Icon(Icons.chevron_right_rounded, size: 18, color: kTextMuted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(builder: (context, constraints) {
            final w = constraints.maxWidth;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) {
                final idx = _indexForX(d.localPosition.dx, w, pts.length);
                hapticSelect();
                setState(() => _sel = idx);
              },
              child: SizedBox(
                height: 112,
                width: double.infinity,
                child: CustomPaint(painter: _AcwrTrendPainter(points: pts, selected: sel)),
              ),
            );
          }),
          const SizedBox(height: 6),
          const Text(
            'Tap a point to inspect · sweet spot 0.8–1.3, caution to 1.5',
            style: TextStyle(fontSize: 11.5, color: kTextSecondary),
          ),
        ],
      ),
    );
  }

  int _indexForX(double x, double width, int n) {
    if (n <= 1) return 0;
    const sidePad = 4.0;
    final usable = (width - sidePad * 2).clamp(1.0, double.infinity);
    final slot = usable / (n - 1);
    return ((x - sidePad) / slot).round().clamp(0, n - 1);
  }
}

class _AcwrTrendPainter extends CustomPainter {
  final List<WorkPoint> points;
  final int selected;
  const _AcwrTrendPainter({required this.points, required this.selected});

  static const _tooltipH = 26.0;
  static const _dateLabelH = 14.0;
  static const _sidePad = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    final n = points.length;
    if (n < 2) return;

    final plotTop = _tooltipH + 6;
    final plotBottom = size.height - _dateLabelH - 2;
    final plotH = plotBottom - plotTop;
    final lp = _sidePad, rp = _sidePad;

    double xAt(int i) => lp + (size.width - lp - rp) * i / (n - 1);

    final values = [...points.map((p) => p.acwr), 0.8, 1.3, 1.5];
    double vMin = values.reduce(min);
    double vMax = values.reduce(max);
    if (vMax - vMin < 0.3) {
      final mid = (vMax + vMin) / 2;
      vMin = mid - 0.15;
      vMax = mid + 0.15;
    }
    final rangePad = (vMax - vMin) * 0.15;
    vMin -= rangePad;
    vMax += rangePad;
    double yFor(double v) => plotBottom - ((v - vMin) / (vMax - vMin)) * plotH;

    // Zone reference lines — thresholds match _acwrColor/_acwrZone elsewhere.
    void zoneLine(double v, Color c, {bool dashed = false}) {
      final y = yFor(v);
      if (dashed) {
        const dash = 4.0, gap = 4.0;
        var x = lp;
        final paint = Paint()..color = c..strokeWidth = 1;
        while (x < size.width - rp) {
          canvas.drawLine(Offset(x, y), Offset(min(x + dash, size.width - rp), y), paint);
          x += dash + gap;
        }
      } else {
        canvas.drawLine(Offset(lp, y), Offset(size.width - rp, y), Paint()..color = c..strokeWidth = 1);
      }
      final tp = _layout(v.toStringAsFixed(1), TextStyle(fontSize: 10, color: c, fontWeight: FontWeight.w600));
      tp.paint(canvas, Offset(size.width - rp - tp.width, y - tp.height - 2));
    }

    zoneLine(0.8, kTextSecondary);
    zoneLine(1.3, kTextSecondary);
    zoneLine(1.5, kDanger, dashed: true);

    // Trend line + points, coloured by today's zone.
    final lineColor = _acwrZoneColor(points.last.acwr);
    final linePaint = Paint()
      ..color = lineColor
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()..moveTo(xAt(0), yFor(points[0].acwr));
    for (int i = 1; i < n; i++) {
      path.lineTo(xAt(i), yFor(points[i].acwr));
    }
    canvas.drawPath(path, linePaint);

    for (int i = 0; i < n; i++) {
      final c = Offset(xAt(i), yFor(points[i].acwr));
      if (i == selected) {
        canvas.drawCircle(c, 4.5, Paint()..color = kTextPrimary);
        canvas.drawCircle(c, 4.5, Paint()..color = lineColor..style = PaintingStyle.stroke..strokeWidth = 2);
      } else {
        canvas.drawCircle(c, 3, Paint()..color = kCard);
        canvas.drawCircle(c, 3, Paint()..color = lineColor..style = PaintingStyle.stroke..strokeWidth = 1.4);
      }
    }

    // Date labels — at least first/last, plus evenly spaced in between.
    final step = n > 6 ? (n / 4).ceil() : max(1, n - 1);
    for (int i = 0; i < n; i += step) {
      _paintDateLabel(canvas, points[i].d, xAt(i), size.height - _dateLabelH + 2);
    }
    if ((n - 1) % step != 0) {
      _paintDateLabel(canvas, points[n - 1].d, xAt(n - 1), size.height - _dateLabelH + 2);
    }

    // Selected-point tooltip — clamped against this canvas's own `size`,
    // which (there being no horizontal scroller here) always equals the
    // visible viewport, so the bubble can never land outside it.
    final sp = points[selected];
    final label = '${sp.d} · ${sp.acwr.toStringAsFixed(2)}';
    final tp = _layout(label, const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextPrimary));
    const hPad = 8.0, vPad = 5.0;
    final bw = tp.width + hPad * 2;
    final bh = tp.height + vPad * 2;
    var bx = xAt(selected) - bw / 2;
    bx = bx.clamp(0.0, max(0.0, size.width - bw));
    const by = 2.0;
    final rrect = RRect.fromRectAndRadius(Rect.fromLTWH(bx, by, bw, bh), const Radius.circular(8));
    canvas.drawRRect(rrect, Paint()..color = kSurface);
    canvas.drawRRect(rrect, Paint()..color = kBorderBright..style = PaintingStyle.stroke..strokeWidth = 0.6);
    tp.paint(canvas, Offset(bx + hPad, by + vPad));
  }

  void _paintDateLabel(Canvas canvas, String s, double cx, double y) {
    final tp = _layout(s, const TextStyle(fontSize: 10.5, color: kTextSecondary));
    tp.paint(canvas, Offset((cx - tp.width / 2).clamp(0.0, double.infinity), y));
  }

  TextPainter _layout(String s, TextStyle style) =>
      TextPainter(text: TextSpan(text: s, style: style), textDirection: TextDirection.ltr)..layout();

  @override
  bool shouldRepaint(covariant _AcwrTrendPainter old) =>
      old.points != points || old.selected != selected;
}

/// Same thresholds as the private `_acwrColor`/`_acwrZone` helpers on the
/// Recovery tab and Workload Monitor screens.
Color _acwrZoneColor(double v) {
  if (v <= 0) return kTextMuted;
  if (v < 0.8) return kInfo;
  if (v <= 1.3) return kSuccess;
  if (v <= 1.5) return kWarn;
  return kDanger;
}
