import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Audits the app's own Android manifest. (The merged release manifest is
/// checked after a build with: aapt dump permissions app-release.apk.)
void main() {
  final manifest =
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
  // Ignore commented-out templates (e.g. the App Links filter)
  final active = manifest.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');

  bool requests(String permission) => RegExp(
        '<uses-permission android:name="android.permission.$permission"'
        r'(?![^>]*tools:node="remove")',
      ).hasMatch(active);

  bool removes(String permission) => RegExp(
        '<uses-permission android:name="android.permission.$permission"'
        r'[^>]*tools:node="remove"',
      ).hasMatch(active);

  test('keeps what the app needs', () {
    expect(requests('INTERNET'), isTrue);
    expect(requests('POST_NOTIFICATIONS'), isTrue); // asked in context
    expect(requests('USE_BIOMETRIC'), isTrue); // optional app lock
  });

  test('strips broad permissions that plugins would add', () {
    for (final p in [
      'READ_MEDIA_IMAGES',
      'READ_MEDIA_VIDEO',
      'READ_MEDIA_AUDIO',
      'READ_EXTERNAL_STORAGE',
      'RECEIVE_BOOT_COMPLETED',
    ]) {
      expect(removes(p), isTrue, reason: '$p should be removed');
      expect(requests(p), isFalse, reason: '$p should not be requested');
    }
  });

  test('voice notes and meetings: microphone and camera, nothing broader',
      () {
    expect(requests('RECORD_AUDIO'), isTrue); // voice notes + meetings
    expect(requests('CAMERA'), isTrue); // video meetings only
    expect(requests('MODIFY_AUDIO_SETTINGS'), isTrue); // speaker/earpiece
    // Devices without a camera can still install the app.
    expect(
        active,
        contains(
            '<uses-feature android:name="android.hardware.camera" android:required="false"/>'));
  });

  test('background calls: one private foreground service, minimal types', () {
    expect(requests('FOREGROUND_SERVICE'), isTrue);
    expect(requests('FOREGROUND_SERVICE_MICROPHONE'), isTrue);
    expect(requests('FOREGROUND_SERVICE_MEDIA_PLAYBACK'), isTrue);
    // The camera pauses in the background: no camera service type.
    expect(requests('FOREGROUND_SERVICE_CAMERA'), isFalse);
    expect(requests('FOREGROUND_SERVICE_PHONE_CALL'), isFalse);
    expect(requests('MANAGE_OWN_CALLS'), isFalse);
    final service = RegExp(r'<service[^>]*android:name="\.CallService"[^>]*/>')
        .firstMatch(active)
        ?.group(0);
    expect(service, isNotNull);
    expect(service, contains('android:exported="false"'));
    expect(service, contains('android:foregroundServiceType="microphone|mediaPlayback"'));
    // Bluetooth headsets: asked only when chosen in a meeting.
    expect(requests('BLUETOOTH_CONNECT'), isTrue);
    expect(requests('BLUETOOTH_SCAN'), isFalse);
  });

  test('call service stops with the call and never restarts on its own', () {
    final kt = File(
            'android/app/src/main/kotlin/com/ellimate/ellimate/CallService.kt')
        .readAsStringSync();
    expect(kt, contains('START_NOT_STICKY'));
    expect(RegExp(r'\bSTART_STICKY\b').hasMatch(kt), isFalse);
    expect(kt, contains('onTaskRemoved'));
    expect(kt, contains('FOREGROUND_SERVICE_TYPE_MICROPHONE'));
    expect(kt, contains('setOngoing(true)'));
    expect(kt, contains('"Leave"'));
    final main = File(
            'android/app/src/main/kotlin/com/ellimate/ellimate/MainActivity.kt')
        .readAsStringSync();
    expect(main, contains('FlutterFragmentActivity')); // biometrics need it
    expect(main, contains('com.ellimate.ellimate/call'));
  });

  test('asks for nothing it does not use', () {
    for (final p in [
      'ACCESS_FINE_LOCATION',
      'ACCESS_COARSE_LOCATION',
      'READ_CONTACTS',
      'WRITE_EXTERNAL_STORAGE',
      'MANAGE_EXTERNAL_STORAGE',
      'SCHEDULE_EXACT_ALARM',
      'USE_EXACT_ALARM',
      'SYSTEM_ALERT_WINDOW',
    ]) {
      expect(requests(p), isFalse, reason: p);
    }
  });

  test('no scheduled-notification receivers (nothing is scheduled)', () {
    expect(active, isNot(contains('ScheduledNotificationBootReceiver')));
    expect(active, isNot(contains('android.intent.action.BOOT_COMPLETED')));
  });

  test('invitation links: custom scheme active, https only once verified',
      () {
    expect(active, contains('android:scheme="ellimate"'));
    expect(active, isNot(contains('YOUR_DOMAIN')));
    expect(active, contains('flutter_deeplinking_enabled'));
  });

  test('push notifications use the app icon and a default channel', () {
    expect(active, contains('default_notification_icon'));
    expect(active, contains('default_notification_channel_id'));
  });
}
