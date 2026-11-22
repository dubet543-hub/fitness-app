import 'dart:async';

import 'package:flutter/material.dart';
import '../api_service.dart';
import '../core/theme.dart';
import '../navigation/main_shell.dart';
import '../services/dashboard_metrics.dart';
import '../services/entitlements.dart';
import '../services/local_log_store.dart';
import '../services/social_auth.dart';
import '../widgets/common_widgets.dart';
import 'cricket_player_details_screen.dart';
import 'legal_consent_gate.dart';
import 'legal_pages.dart';
import 'login_screen.dart';
import 'otp_screen.dart';
import 'register_screen.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  ApiUser? _user;
  bool _checking = true;
  bool _showRegister = false;
  bool _showOtp = false;
  // Set when a restored session predates the current Terms & Privacy Policy —
  // sign-ins made through the login/register form accept there instead.
  bool _needsLegal = false;

  @override
  void initState() {
    super.initState();
    _restoreSession();
  }

  Future<void> _restoreSession() async {
    // One-time (then a no-op forever after) cleanup for a device upgrading
    // from before Step 19C.7 — see LocalLogStore.purgeLegacyPlaintextPassword.
    unawaited(LocalLogStore.purgeLegacyPlaintextPassword());
    final token = await ApiService.getToken();
    ApiUser? user;
    if (token != null) {
      // Validate token with the backend; only a real 401/403 rejection logs
      // the user out. A network error (offline, backend momentarily down)
      // keeps the cached session instead of discarding valid credentials.
      try {
        user = await ApiService.verifyToken();
        if (user == null) await ApiService.clearSession();
      } catch (_) {
        user = await ApiService.getCachedUser();
      }
      if (user != null) EntitlementsService.load(refresh: true).ignore();
    }
    // Scopes the Bio Lab local history (Posture/Running/Bowling/BCA) to this
    // account, or to "no account" (null) if the session didn't restore —
    // this must happen before anything under MainShell can read that
    // history. See local_log_store.dart's account-isolation note.
    LocalLogStore.setCurrentAccount(user?.id);
    final accepted = await LocalLogStore.hasAcceptedLegal(kLegalVersion);
    if (mounted) {
      setState(() {
        _user       = user;
        _needsLegal = user != null && !accepted;
        _checking   = false;
      });
    }
  }

  Future<void> _signInWithEmail(String email, String password) async {
    final result = await ApiService.login(email: email, password: password);
    AthleteMetricsService.invalidate(); // drop any prior user's cached metrics
    await EntitlementsService.invalidate();
    LocalLogStore.setCurrentAccount(result.user.id);
    EntitlementsService.load(refresh: true).ignore(); // prime plan gates
    if (mounted) setState(() { _user = result.user; _needsLegal = false; });
  }

  /// Runs a provider flow. Returns false when the user cancelled, so the
  /// caller knows not to record consent for a sign-in that never happened.
  Future<bool> _signInWithProvider(SocialProvider provider) async {
    final result = await SocialAuth.signIn(provider);
    if (result == null) return false;
    AthleteMetricsService.invalidate();
    await EntitlementsService.invalidate();
    LocalLogStore.setCurrentAccount(result.user.id);
    EntitlementsService.load(refresh: true).ignore();
    if (mounted) setState(() { _user = result.user; _needsLegal = false; });
    return true;
  }

  Future<void> _register(String name, String email, String password, String? sport) async {
    final result = await ApiService.register(
      name: name, email: email, password: password, sport: sport);
    AthleteMetricsService.invalidate();
    await EntitlementsService.invalidate();
    LocalLogStore.setCurrentAccount(result.user.id);
    EntitlementsService.load(refresh: true).ignore();
    if (mounted) {
      setState(() { _user = result.user; _needsLegal = false; _showRegister = false; });
    }
  }

  Future<void> _requestOtp(String email) => ApiService.requestOtp(email: email);

  /// Verifies the emailed code; the backend logs in if the account exists or
  /// creates one otherwise, so this mirrors _signInWithEmail either way.
  Future<void> _verifyOtpAndSignIn(String email, String code) async {
    final result = await ApiService.verifyOtp(email: email, code: code);
    AthleteMetricsService.invalidate();
    await EntitlementsService.invalidate();
    LocalLogStore.setCurrentAccount(result.user.id);
    EntitlementsService.load(refresh: true).ignore();
    if (mounted) setState(() { _user = result.user; _needsLegal = false; _showOtp = false; });
  }

  Future<void> _signOut() async {
    await ApiService.clearSession();
    // A "remember me" password must not outlive an explicit sign-out — it
    // would otherwise stay saved on-device and silently pre-fill the login
    // form for the next person who opens the app on this phone.
    await LocalLogStore.clearCredentials();
    // Consent flags and today's recovery-log gate are not account-scoped
    // (see local_log_store.dart) — clear them explicitly so the next
    // account to sign in on this device never inherits this account's
    // choices. The Bio Lab assessment histories themselves need no action
    // here: they are account-scoped and untouched by a sign-out, so this
    // account's own saved results are exactly where they'll be when it
    // signs back in.
    await LocalLogStore.clearAccountSwitchState();
    await SocialAuth.signOut(); // so the next Google sign-in re-shows the picker
    AthleteMetricsService.invalidate();
    await EntitlementsService.invalidate();
    LocalLogStore.setCurrentAccount(null);
    if (mounted) setState(() { _user = null; _needsLegal = false; });
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) return const _SplashScreen();
    if (_user != null && _needsLegal) {
      return LegalConsentGate(
        onAccepted: () => setState(() => _needsLegal = false),
        onSignOut: _signOut,
      );
    }
    // Step 22 — mandatory Cricket Player Details. profileComplete is always
    // server-computed (see User.cricketProfileComplete on the backend) and
    // re-arrives fresh on every login/register/restore via /me, so there is
    // no local-only flag here to go stale or be bypassed by a restart —
    // _user itself IS the source of truth. Checked AFTER the legal gate
    // (accepting Terms/Privacy is the one thing that has to come first) and
    // BEFORE MainShell ever builds, the same blocking pattern as that gate.
    if (_user != null && !_user!.profileComplete) {
      return CricketPlayerDetailsScreen(
        email: _user!.email,
        existing: _user!.cricketProfile,
        onSaved: (updated) => setState(() => _user = updated),
        onSignOut: _signOut,
      );
    }
    if (_user != null) {
      return MainShell(
        name:     _user!.name,
        email:    _user!.email,
        photoUrl: _user!.photoUrl,
        onLogout: _signOut,
      );
    }
    if (_showOtp) {
      return OtpScreen(
        onRequestOtp: _requestOtp,
        onVerifyOtp: _verifyOtpAndSignIn,
        onBack: () => setState(() => _showOtp = false),
      );
    }
    if (_showRegister) {
      return RegisterScreen(
        onRegister: _register,
        onBackToLogin: () => setState(() => _showRegister = false),
      );
    }
    return LoginScreen(
      onEmailSignIn: _signInWithEmail,
      onSocialSignIn: _signInWithProvider,
      onCreateAccount: () => setState(() => _showRegister = true),
    );
  }
}

/// Shown while the stored session is validated: the mark and a small spinner,
/// nothing else.
class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: kBg,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BrandLogo(width: 160),
            SizedBox(height: 32),
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: kTextSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
