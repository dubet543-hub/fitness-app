import '../api_service.dart';
import '../models/motion_lab_models.dart';
import 'local_log_store.dart';

/// What a Motion Lab entry point (ExploreTab, PlayerDashboardScreen) should
/// do with a navigation attempt, after combining the server's answer (when
/// the Step 19C.10 rollout flag is on) with the existing local cooldown
/// check (which always runs, flag or no flag — see the class doc on
/// [MotionLabEligibilityController]).
enum MotionLabGateDecision {
  /// Navigate — both the local check and (if consulted) the server agree
  /// this is allowed right now.
  allow,

  /// Blocked by the existing local 14-day cooldown. Carries [nextAvailableAt]
  /// when known, for the existing "Tool locked" sheet.
  localCooldown,

  /// The server was consulted (rollout flag on) and returned a specific,
  /// well-formed denial — show its real reason, never an invented one.
  serverDenied,

  /// The server was supposed to be consulted (rollout flag on) but
  /// couldn't be reached, or returned something unparsable. Fails CLOSED —
  /// this is not treated as "allow", per Step 19C.10's explicit rule that
  /// an unavailable backend is never silent permission.
  serverUnavailable,
}

class MotionLabGateResult {
  final MotionLabGateDecision decision;
  final DateTime? nextAvailableAt;
  final MotionLabReasonCode? reasonCode;
  final String? message;

  const MotionLabGateResult(this.decision, {this.nextAvailableAt, this.reasonCode, this.message});

  bool get allowed => decision == MotionLabGateDecision.allow;
}

/// Shared gate for every Motion Lab navigation entry point. The backend's
/// GET /eligibility is now the PRIMARY and first-consulted source (the Step
/// 19C.10 rollout flag, `ApiService.motionLabServerEligibilityEnabled`, is
/// no longer read here) — see this session's "server-as-source-of-truth"
/// decision: local storage is unreliable (it can be stale, cleared, or out
/// of sync with what the server actually has) and must never be the thing
/// that decides access on its own.
///
/// The existing LOCAL 14-day cooldown (LocalLogStore.*NextAvailable) is now
/// consulted ONLY as a fallback, and only to produce a more specific denial
/// (a cooldown date) when the server can't be reached — it is never used to
/// deny a tap the server would have allowed (it isn't checked until after
/// the server call fails), and it is never used to ALLOW a tap either: an
/// unreachable/unparsable server response still fails CLOSED, exactly as
/// before, whether or not local thinks the tool is unlocked.
///
/// Never caches an "eligible" result across calls or across taps — each
/// check is a fresh request, since eligibility (especially the cooldown)
/// can change between one tap and the next.
class MotionLabEligibilityController {
  MotionLabEligibilityController._();

  static Future<MotionLabGateResult> check({
    required MotionLabTool tool,
    required Future<bool> Function() isLocalLocked,
    required Future<DateTime?> Function() localNextAvailable,
  }) async {
    // Capture the account identity the check started against, so a
    // response that comes back after an account switch (sign-out/sign-in
    // mid-request) is never applied to the wrong account's navigation.
    final startedForAccount = LocalLogStore.currentAccountId;

    try {
      final eligibility = await ApiService.fetchMotionLabEligibility(tool);
      if (LocalLogStore.currentAccountId != startedForAccount) {
        // The signed-in account changed while this request was in flight —
        // the answer we just got may not even be about this account.
        // Never apply it; let the caller decide to retry.
        return const MotionLabGateResult(MotionLabGateDecision.serverUnavailable,
            message: 'Please try again.');
      }
      if (eligibility.eligible) {
        return const MotionLabGateResult(MotionLabGateDecision.allow);
      }
      return MotionLabGateResult(
        MotionLabGateDecision.serverDenied,
        nextAvailableAt: eligibility.nextAvailableAt,
        reasonCode: eligibility.reasonCode,
      );
    } catch (e) {
      // Network failure, expired JWT, server error, or a response this
      // client build couldn't parse. The server is the source of truth and
      // is required here, so being unable to reach it must never be read
      // as "so allow it locally instead" — this still fails CLOSED. Local
      // storage is consulted only now, and only to turn that denial into a
      // specific cooldown date when it has one; it never grants access.
      if (await isLocalLocked()) {
        final next = await localNextAvailable();
        return MotionLabGateResult(MotionLabGateDecision.localCooldown, nextAvailableAt: next);
      }
      final message = e is MotionLabApiException ? e.message : 'Could not reach the server.';
      return MotionLabGateResult(MotionLabGateDecision.serverUnavailable, message: message);
    }
  }

  /// A short, safe-to-show label for a [MotionLabGateResult] that isn't
  /// [MotionLabGateDecision.allow] — never the raw server error text.
  static String messageFor(MotionLabGateResult result) {
    switch (result.decision) {
      case MotionLabGateDecision.allow:
        return '';
      case MotionLabGateDecision.localCooldown:
        return 'This tool is on cooldown.';
      case MotionLabGateDecision.serverDenied:
        return switch (result.reasonCode) {
          MotionLabReasonCode.releaseHeldBack => 'Not available for your account right now.',
          MotionLabReasonCode.subscriptionRequired => 'Not included in your current plan.',
          MotionLabReasonCode.cooldownActive => 'This tool is on cooldown.',
          MotionLabReasonCode.unsupportedTool => 'This tool is not available.',
          _ => 'Not available right now.',
        };
      case MotionLabGateDecision.serverUnavailable:
        return result.message ?? 'Could not reach the server. Please try again.';
    }
  }
}
