import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether this installation has shown the permissions introduction.
class PermissionOnboarding {
  PermissionOnboarding._();

  static const _key = 'permission_onboarding_done_v1';
  static bool _done = true;

  /// Mobile only: browsers ask for permissions on their own.
  static bool get applies =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static bool get done => _done || !applies;

  static Future<void> load() async {
    if (!applies) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      _done = prefs.getBool(_key) ?? false;
    } catch (_) {
      _done = true; // never block the app
    }
  }

  static Future<void> markDone() async {
    _done = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, true);
    } catch (_) {}
  }
}
