import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/theme.dart';
import '../services/app_version_check.dart';

/// Wraps the app's launch flow (see main.dart) with the "update available"
/// prompt. Inert by default: with no appVersionLatest/appVersionMinimum
/// configured on the backend, [AppVersionCheck.check] always reports both
/// flags false, so this renders [child] immediately and nothing else ever
/// shows. A failed/offline check (returns null) behaves the same way — this
/// never blocks app usage on its own account.
///
/// - updateRequired: a non-dismissible full-screen block, shown instead of
///   [child], until the athlete updates.
/// - updateAvailable (soft): a dismissible banner shown above [child] for
///   the rest of this session; dismissing it doesn't suppress updateRequired
///   if the server later reports that too (checked once per app launch).
class AppUpdateGate extends StatefulWidget {
  final Widget child;
  const AppUpdateGate({super.key, required this.child});

  @override
  State<AppUpdateGate> createState() => _AppUpdateGateState();
}

class _AppUpdateGateState extends State<AppUpdateGate> {
  AppVersionCheckResult? _result;
  bool _bannerDismissed = false;

  @override
  void initState() {
    super.initState();
    // Fire-and-forget: the child renders immediately regardless of how long
    // (or whether) this resolves, so a slow/unreachable version-check
    // endpoint never delays app launch.
    AppVersionCheck.check().then((result) {
      if (mounted && result != null) setState(() => _result = result);
    });
  }

  Future<void> _openStore() async {
    final uri = Uri.parse(AppVersionCheck.storeUrl());
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    if (_result?.updateRequired == true) {
      return _UpdateRequiredScreen(
        message: _result!.message,
        onUpdate: _openStore,
      );
    }
    if (_result?.updateAvailable == true && !_bannerDismissed) {
      return Stack(
        children: [
          widget.child,
          _UpdateAvailableBanner(
            message: _result!.message,
            onUpdate: _openStore,
            onDismiss: () => setState(() => _bannerDismissed = true),
          ),
        ],
      );
    }
    return widget.child;
  }
}

/// Non-dismissible — matches the visual convention used by Motion Lab's own
/// blocking phases (e.g. bowling_analysis_screen's "insufficient motion"
/// screen): centered icon, title, body copy, one primary action.
class _UpdateRequiredScreen extends StatelessWidget {
  final String message;
  final VoidCallback onUpdate;
  const _UpdateRequiredScreen({required this.message, required this.onUpdate});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.system_update_rounded, size: 40, color: kTextMuted),
                const SizedBox(height: 16),
                const Text(
                  'Update required',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.2),
                ),
                const SizedBox(height: 6),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4),
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: onUpdate,
                  child: const Text('Update Now'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Dismissible soft nudge, pinned to the top over whatever screen is
/// currently showing.
class _UpdateAvailableBanner extends StatelessWidget {
  final String message;
  final VoidCallback onUpdate;
  final VoidCallback onDismiss;
  const _UpdateAvailableBanner({
    required this.message,
    required this.onUpdate,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(kGutter, 10, kGutter, 0),
          child: Material(
            color: kCard,
            borderRadius: BorderRadius.circular(kRadiusSm),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
              child: Row(
                children: [
                  const Icon(Icons.system_update_rounded, size: 20, color: kAccent),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      message,
                      style: const TextStyle(fontSize: 13.5, color: kTextPrimary, height: 1.3),
                    ),
                  ),
                  TextButton(onPressed: onUpdate, child: const Text('Update')),
                  IconButton(
                    onPressed: onDismiss,
                    icon: const Icon(Icons.close_rounded, size: 18, color: kTextMuted),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
