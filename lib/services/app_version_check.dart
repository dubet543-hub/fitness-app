import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';

import '../api_service.dart';

/// Result of comparing the running build's marketing version against the
/// server-configured targets (GET /api/app-version). See
/// backend/utils/appVersion.js for how updateAvailable/updateRequired are
/// derived — this just carries that answer plus the store link to open.
class AppVersionCheckResult {
  final bool updateAvailable;
  final bool updateRequired;
  final String message;

  const AppVersionCheckResult({
    required this.updateAvailable,
    required this.updateRequired,
    required this.message,
  });
}

class AppVersionCheck {
  AppVersionCheck._();

  /// Runs the check against the server. Returns null on ANY failure
  /// (offline, backend unreachable, unexpected response) — this feature
  /// must never block or interfere with app usage just because the version
  /// check itself couldn't complete, so callers treat null exactly like "no
  /// update to report".
  static Future<AppVersionCheckResult?> check() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final data = await ApiService.checkAppVersion(info.version);
      return AppVersionCheckResult(
        updateAvailable: data['updateAvailable'] == true,
        updateRequired: data['updateRequired'] == true,
        message: (data['message'] as String?)?.trim().isNotEmpty == true
            ? data['message'] as String
            : 'A new version of SolidCore AMS is available.',
      );
    } catch (_) {
      return null;
    }
  }

  /// Where "Update Now" / "View in Store" sends the athlete.
  ///
  /// Android: the Play Store listing is reliable from just the package
  /// name, which this app always has. iOS has no equivalent — Apple's
  /// listing URL needs the app's numeric App Store ID, which isn't recorded
  /// anywhere in this project. Rather than fabricate one, this reads an
  /// optional IOS_APP_STORE_ID from assets/config.json/.env (same pattern as
  /// every other optional AppConfig value) and falls back to an Apple
  /// search for the app's name when it isn't set — a real admin can add the
  /// real ID later with no code change once the app is actually live on
  /// the App Store.
  static String storeUrl() {
    if (Platform.isIOS) {
      final id = AppConfig.iosAppStoreId;
      return id != null
          ? 'https://apps.apple.com/app/id$id'
          : 'https://apps.apple.com/search?term=SolidCore%20AMS';
    }
    return 'https://play.google.com/store/apps/details?id=com.solidcore.ams';
  }
}
