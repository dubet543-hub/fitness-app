import 'package:flutter/material.dart';
import '../api_service.dart';
import '../core/theme.dart';
import '../posture_screen.dart';
import '../running_analysis_screen.dart';
import '../bowling_analysis_screen.dart';
import '../models/motion_lab_models.dart';
import '../services/entitlements.dart';
import '../services/local_log_store.dart';
import '../services/motion_lab_eligibility_controller.dart';
import '../widgets/common_widgets.dart';
import '../widgets/feature_gate.dart';

class ExploreTab extends StatefulWidget {
  const ExploreTab({super.key});

  @override
  State<ExploreTab> createState() => _ExploreTabState();
}

class _ExploreTabState extends State<ExploreTab> {
  DateTime? _postureNext;
  DateTime? _runningNext;
  DateTime? _bowlingNext;
  bool _loading = true;
  // True when the lock state shown is a local-cache fallback (the server
  // couldn't be reached) rather than the live server answer — surfaced as a
  // small, understated indicator so a stale/offline read is never presented
  // as current without saying so. Never blocks the UI either way: a tool
  // still opens/locks based on whatever source actually answered.
  bool _offline = false;
  // Which tool (if any) currently has an eligibility check in flight —
  // guards against a second tap firing a duplicate check, and drives the
  // tile's own loading spinner (see _MotionToolRow).
  String? _checkingFeature;

  @override
  void initState() {
    super.initState();
    _loadLockState();
  }

  /// Server-primary lock-state read, per tool: the server's GET /eligibility
  /// already combines release-holdback + subscription + the 14-day cooldown
  /// into one answer, so a cooldown-specific [nextAvailable] date is only
  /// derived when that's actually why it's not eligible — any other denial
  /// reason (paywall, release holdback) is handled separately at tap time by
  /// FeatureGate, not by this row's date-based lock display. Falls back to
  /// the local-storage-derived date if the server can't be reached, so a
  /// user can still see *something* offline rather than a blank/broken row
  /// — this is the one place local storage still matters for Motion Lab.
  Future<DateTime?> _serverOrLocalNextAvailable(
    MotionLabTool tool,
    Future<DateTime?> Function() localFallback,
  ) async {
    try {
      final eligibility = await ApiService.fetchMotionLabEligibility(tool);
      if (!eligibility.eligible && eligibility.reasonCode == MotionLabReasonCode.cooldownActive) {
        return eligibility.nextAvailableAt;
      }
      return null; // eligible, or denied for a non-cooldown reason — never locked by date either way
    } catch (_) {
      if (mounted) setState(() => _offline = true);
      return localFallback();
    }
  }

  Future<void> _loadLockState() async {
    if (mounted) setState(() => _offline = false);
    final results = await Future.wait([
      _serverOrLocalNextAvailable(MotionLabTool.posture, LocalLogStore.postureNextAvailable),
      _serverOrLocalNextAvailable(MotionLabTool.running, LocalLogStore.runningNextAvailable),
      _serverOrLocalNextAvailable(MotionLabTool.bowling, LocalLogStore.bowlingNextAvailable),
    ]);
    if (!mounted) return;
    setState(() {
      _postureNext = results[0];
      _runningNext = results[1];
      _bowlingNext = results[2];
      _loading = false;
    });
  }

  bool _isLocked(DateTime? nextAvailable) =>
      nextAvailable != null && DateTime.now().isBefore(nextAvailable);

  /// Runs the tool if it's unlocked; otherwise shows how long until it opens
  /// again, and re-checks the lock state on return (a fresh check just taken
  /// re-locks the card without needing to leave and re-enter this tab).
  ///
  /// Step 19C.10: also consults the backend's GET /eligibility when the
  /// rollout flag is on (see ApiService.motionLabServerEligibilityEnabled)
  /// — a server denial is never overridden by this screen's own local
  /// "unlocked" read, and an unreachable server (when the flag says it's
  /// required) fails this specific attempt closed rather than falling
  /// back to the local answer. See MotionLabEligibilityController.
  Future<void> _openTool(DateTime? nextAvailable, Widget Function() builder,
      String featureKey) async {
    if (_checkingFeature != null) return; // a check is already in flight — ignore the repeat tap
    final tool = MotionLabToolApi.fromApiValue(featureKey);
    if (tool == null) return; // not a Motion Lab feature key — nothing to check

    setState(() => _checkingFeature = featureKey);
    final result = await MotionLabEligibilityController.check(
      tool: tool,
      isLocalLocked: () async => _isLocked(nextAvailable),
      localNextAvailable: () async => nextAvailable,
    );
    if (!mounted) return;
    setState(() => _checkingFeature = null);

    if (!result.allowed) {
      final cooldownNext = result.nextAvailableAt ?? nextAvailable;
      if ((result.decision == MotionLabGateDecision.localCooldown ||
              result.reasonCode == MotionLabReasonCode.cooldownActive) &&
          cooldownNext != null) {
        showMotionLabCooldownSheet(context, cooldownNext);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(MotionLabEligibilityController.messageFor(result))),
        );
      }
      return;
    }
    await FeatureGate.push(context, featureKey, builder);
    await _loadLockState();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        bottom: false,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
          padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 28),
          children: [
            // ── Header ──────────────────────────────────────────
            Semantics(
              header: true,
              child: const Text(
                'Motion',
                style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.6, height: 1.15),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Camera-based movement and technique analysis. Each tool reopens 14 days after your last check.',
              style: TextStyle(color: kTextSecondary, fontSize: 15, height: 1.4),
            ),
            if (_offline) ...[
              const SizedBox(height: 10),
              Row(
                children: const [
                  Icon(Icons.cloud_off_rounded, size: 14, color: kTextMuted),
                  SizedBox(width: 6),
                  Text(
                    'Offline — showing cached state',
                    style: TextStyle(color: kTextMuted, fontSize: 12.5, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 28),

            // ── Tools ───────────────────────────────────────────
            const SectionHeader('Analysis tools'),
            const SizedBox(height: 8),
            if (_loading)
              const SizedBox.shrink()
            else
              _Group(
                children: [
                  _MotionToolRow(
                    icon: Icons.accessibility_new_rounded,
                    title: 'Posture',
                    subtitle: 'Body alignment and postural symmetry check',
                    nextAvailable: _postureNext,
                    locked: _isLocked(_postureNext),
                    checking: _checkingFeature == FeatureKeys.posture,
                    onTap: () => _openTool(_postureNext, () => PostureGuideScreen(), FeatureKeys.posture),
                  ),
                  _MotionToolRow(
                    icon: Icons.directions_run_rounded,
                    title: 'Running',
                    subtitle: 'Gait, cadence and running form analysis',
                    nextAvailable: _runningNext,
                    locked: _isLocked(_runningNext),
                    checking: _checkingFeature == FeatureKeys.running,
                    onTap: () => _openTool(_runningNext, () => const RunningAnalysisScreen(), FeatureKeys.running),
                  ),
                  _MotionToolRow(
                    icon: Icons.sports_cricket_rounded,
                    title: 'Bowling',
                    subtitle: 'Fast and spin action biomechanics',
                    nextAvailable: _bowlingNext,
                    locked: _isLocked(_bowlingNext),
                    checking: _checkingFeature == FeatureKeys.bowling,
                    onTap: () => _openTool(_bowlingNext, () => const BowlingAnalysisScreen(), FeatureKeys.bowling),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

// ── Panel / group ─────────────────────────────────────────────────────────────

/// One card holding a list of rows separated by hairlines inset to the text.
class _Group extends StatelessWidget {
  final List<Widget> children;
  const _Group({required this.children});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius),
        side: const BorderSide(color: kBorder, width: 0.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0)
              const Padding(
                padding: EdgeInsets.only(left: 54),
                child: Divider(height: 0.6, thickness: 0.6, color: kBorder),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _MotionToolRow extends StatelessWidget {
  final IconData     icon;
  final String       title, subtitle;
  final VoidCallback onTap;
  final DateTime?    nextAvailable;
  final bool         locked;
  /// True while an eligibility check (local and, when enabled, server) is
  /// in flight for this specific tile — disables the tap and swaps the
  /// trailing chevron/lock for a small spinner, so a slow server check
  /// (Step 19C.10) can never be tapped twice while it's still resolving.
  final bool         checking;

  const _MotionToolRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.nextAvailable,
    this.locked = false,
    this.checking = false,
  });

  String get _statusLabel {
    if (!locked) return nextAvailable == null ? 'Not checked yet' : 'Available now';
    final daysLeft = nextAvailable!.difference(DateTime.now()).inDays + 1;
    return 'Opens in $daysLeft ${daysLeft == 1 ? 'day' : 'days'}';
  }

  @override
  Widget build(BuildContext context) {
    final status = _statusLabel;
    return Semantics(
      button: true,
      label: '$title. $subtitle. $status.',
      excludeSemantics: true,
      child: InkWell(
        onTap: checking ? null : () { hapticSelect(); onTap(); },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 22, color: locked ? kTextMuted : kTextSecondary),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: locked ? kTextSecondary : kTextPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(color: kTextSecondary, fontSize: 14, height: 1.3),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        if (locked) ...[
                          const Icon(Icons.lock_clock_outlined, size: 14, color: kWarn),
                          const SizedBox(width: 5),
                        ],
                        Text(
                          status,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: locked ? kTextSecondary : kTextMuted,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: checking
                    ? const SizedBox(
                        width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: kTextMuted),
                      )
                    : Icon(
                        locked ? Icons.lock_outline_rounded : Icons.chevron_right_rounded,
                        size: locked ? 18 : 20,
                        color: kTextMuted,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
