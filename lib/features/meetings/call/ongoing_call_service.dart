import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps a meeting alive when ElliMate goes to the background or the screen
/// locks. On Android this starts a foreground service with an ongoing
/// "Call in progress" notification (Return / Leave). On iOS the "audio"
/// background mode keeps the call's audio session running; there is no
/// service to start. Elsewhere (web) it does nothing.
class OngoingCallService {
  OngoingCallService._();

  static const _channel = MethodChannel('com.ellimate.ellimate/call');
  static VoidCallback? _onLeave;

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Starts (or updates) the ongoing-call notification. [micActive] decides
  /// the service type: microphone when talking, media playback when only
  /// listening. [onLeave] runs when "Leave" is tapped in the notification.
  /// Returns false if Android refused (the call still works in the app).
  static Future<bool> start({
    required String title,
    required bool micActive,
    required VoidCallback onLeave,
  }) async {
    if (!isSupported) return false;
    _onLeave = onLeave;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'leave') _onLeave?.call();
    });
    try {
      await _channel.invokeMethod('start', {'title': title, 'mic': micActive});
      return true;
    } catch (e) {
      debugPrint('[ElliMate] Ongoing-call service not started: $e');
      return false;
    }
  }

  /// Stops the service and removes the notification.
  static Future<void> stop() async {
    _onLeave = null;
    if (!isSupported) return;
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
  }
}
