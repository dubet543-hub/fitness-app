import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter/services.dart';
import 'api_service.dart';
import 'core/theme.dart';
import 'screens/auth_screen.dart';
import 'services/notification_service.dart';
import 'widgets/app_update_gate.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await dotenv.load(fileName: '.env');
  } catch (_) {}
  await ApiService.loadConfig();
  // Step 20A, Phase 4 — debug-only, so this never prints in a release
  // binary (kDebugMode is a compile-time constant and is stripped out
  // entirely): makes it possible to actually verify, from the device log,
  // which backend a staging/debug build is pointed at before trusting any
  // test result from it.
  if (kDebugMode) {
    debugPrint('✓ API base URL: ${ApiService.baseUrl}');
    debugPrint('✓ Motion Lab server eligibility: ${ApiService.motionLabServerEligibilityEnabled}');
  }
  runApp(const FitnessApp());

  // Android permission dialogs require a resumed Activity. Calling the
  // notification plugin before runApp() can make POST_NOTIFICATIONS (and the
  // exact-alarm settings intent) fail silently on Android while still working
  // on iOS. Wait until the first frame so the Activity is ready.
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    try {
      await NotificationService.init();
    } catch (_) {}
  });
}

class FitnessApp extends StatelessWidget {
  const FitnessApp({super.key});

  @override
  Widget build(BuildContext context) {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: kBg,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'SOLIDCORE AMS',
      theme: buildAppTheme(),
      darkTheme: buildAppTheme(),
      themeMode: ThemeMode.dark,
      home: const AppUpdateGate(child: AuthScreen()),
    );
  }
}
