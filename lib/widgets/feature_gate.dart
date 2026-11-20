import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../screens/subscription_page.dart';
import '../services/entitlements.dart';

// ── Feature gating UI ───────────────────────────────────────────────────────
//
// The backend already refuses locked API calls (requireFeature middleware);
// this layer keeps the app honest about it: gated entry points check the
// cached entitlements before navigating, and every gated screen is wrapped in
// a FeatureGuard so no navigation path — deep link, dashboard shortcut, or
// anything missed — can render a locked feature.

class FeatureGate {
  FeatureGate._();

  /// Navigate to a gated screen, or show the lock sheet if the athlete's plan
  /// doesn't include [feature].
  static Future<void> push(
    BuildContext context,
    String feature,
    Widget Function() builder,
  ) async {
    try {
      await EntitlementsService.load();
    } catch (_) {
      // Offline with no cached entitlements — fall through; has() returns
      // false and the sheet explains. The server would refuse anyway.
    }
    if (!context.mounted) return;
    if (EntitlementsService.has(feature)) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => builder()));
    } else {
      showFeatureLockSheet(context, feature);
    }
  }
}

/// Shared "tool locked" sheet for the Motion Lab 14-day cooldown — shown by
/// both explore_tab.dart's own tiles and PlayerDashboardScreen's "Run"
/// buttons, so a direct dashboard shortcut shows the exact same message
/// and enforces the exact same local check as the tab it was duplicated
/// from, rather than silently skipping it (see player_dashboard_screen.dart's
/// _runThen for why this needed extracting out).
void showMotionLabCooldownSheet(BuildContext context, DateTime nextAvailable) {
  final daysLeft = nextAvailable.difference(DateTime.now()).inDays + 1;
  showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(kGutter, 10, kGutter, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(color: kBorderBright, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 20),
            const Icon(Icons.lock_clock_outlined, color: kTextSecondary, size: 28),
            const SizedBox(height: 12),
            Semantics(
              header: true,
              child: const Text(
                'Tool locked',
                style: TextStyle(color: kTextPrimary, fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'This check runs once every 14 days, so results reflect a real change '
              'rather than day-to-day noise. It opens again in $daysLeft '
              '${daysLeft == 1 ? 'day' : 'days'}.',
              style: const TextStyle(color: kTextSecondary, fontSize: 15, height: 1.45),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Got it'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Human name for a feature key (server-provided vocabulary, with fallback).
String featureDisplayName(String feature) {
  final names = EntitlementsService.current?.featureNames ?? const {};
  return names[feature] ??
      feature.split('_').map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}').join(' ');
}

/// Bottom sheet shown when a locked feature is tapped.
void showFeatureLockSheet(BuildContext context, String feature) {
  final ent = EntitlementsService.current;
  // Cheapest active plan that would unlock this feature.
  PlanInfo? unlockPlan;
  for (final p in ent?.plans ?? const <PlanInfo>[]) {
    if (p.features.contains(feature) &&
        (unlockPlan == null || p.priceInr < unlockPlan.priceInr)) {
      unlockPlan = p;
    }
  }

  final message = switch (ent?.status) {
    'suspended' => 'Your subscription is suspended. Contact support to restore access.',
    'expired' || 'cancelled' =>
      'Your subscription has ended. All your data is safely retained — renew to pick up right where you left off.',
    'trial' || 'active' || 'grace' =>
      'This feature isn\'t included in your current plan.',
    _ => 'An active subscription is needed to use this feature.',
  };

  showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    // Size to the content (not the default 9/16 cap) so long messages and
    // large text settings never overflow on small phones.
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
        decoration: BoxDecoration(
          color: kSurface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: kBorder, width: 0.6),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(color: kBorderBright, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 24),
            const Icon(Icons.lock_outline_rounded, size: 40, color: kTextMuted),
            const SizedBox(height: 14),
            Semantics(
              header: true,
              child: Text(
                '${featureDisplayName(feature)} is locked',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.3),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.45),
            ),
            if (unlockPlan != null) ...[
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: kCard,
                  borderRadius: BorderRadius.circular(kRadiusSm),
                  border: Border.all(color: kBorder, width: 0.6),
                ),
                child: Text(
                  'Included in ${unlockPlan.name} — ${formatInr(unlockPlan.priceInr)}/year',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: kTextPrimary),
                ),
              ),
            ],
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: () {
                hapticConfirm();
                Navigator.pop(ctx);
                Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const SubscriptionPage()));
              },
              child: const Text('View plans'),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Not now', style: TextStyle(color: kTextSecondary, fontSize: 15, fontWeight: FontWeight.w500)),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Wraps a gated screen (or embedded panel). Renders the child only when the
/// plan includes [feature]; otherwise shows a locked panel with a path to the
/// plans page. Defence in depth behind the tap-time gates.
class FeatureGuard extends StatelessWidget {
  final String feature;
  final Widget child;
  const FeatureGuard({super.key, required this.feature, required this.child});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Entitlements>(
      // Cached after first call — no per-screen network cost.
      future: EntitlementsService.load().catchError(
          (_) => EntitlementsService.current ??
              const Entitlements(
                status: 'none', plan: null, planName: null, features: {},
                expiresAt: null, trialEndsAt: null, graceEndsAt: null,
                complimentary: false, plans: [], featureNames: {},
              )),
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Scaffold(
            backgroundColor: kBg,
            body: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        if (snap.data!.has(feature)) return child;
        return _LockedScreen(feature: feature);
      },
    );
  }
}

class _LockedScreen extends StatelessWidget {
  final String feature;
  const _LockedScreen({required this.feature});

  @override
  Widget build(BuildContext context) {
    final canPop = Navigator.of(context).canPop();
    return Scaffold(
      backgroundColor: kBg,
      appBar: canPop ? AppBar() : null,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline_rounded, size: 40, color: kTextMuted),
              const SizedBox(height: 16),
              Semantics(
                header: true,
                child: Text(
                  '${featureDisplayName(feature)} is locked',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kTextPrimary),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Upgrade your plan to unlock this feature. Your existing data is '
                'safely retained and will be right here when you do.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: kTextSecondary, height: 1.45),
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: () {
                  hapticConfirm();
                  Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const SubscriptionPage()));
                },
                child: const Text('View plans'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// ₹ with Indian digit grouping (₹20,000 / ₹1,00,000).
String formatInr(int amount) {
  final s = amount.toString();
  if (s.length <= 3) return '₹$s';
  final last3 = s.substring(s.length - 3);
  var rest = s.substring(0, s.length - 3);
  final parts = <String>[];
  while (rest.length > 2) {
    parts.insert(0, rest.substring(rest.length - 2));
    rest = rest.substring(0, rest.length - 2);
  }
  if (rest.isNotEmpty) parts.insert(0, rest);
  return '₹${parts.join(',')},$last3';
}
