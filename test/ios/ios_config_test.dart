import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Static iOS checks (no Mac here: an Xcode build and device test are still
/// needed). They catch configuration that would silently break features.
void main() {
  final plist = File('ios/Runner/Info.plist').readAsStringSync();
  final podfile = File('ios/Podfile').readAsStringSync();
  final pbx = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();

  test('every permission the app asks for is explained', () {
    for (final key in [
      'NSMicrophoneUsageDescription', // voice notes, meetings
      'NSCameraUsageDescription', // photos, video meetings
      'NSPhotoLibraryUsageDescription',
      'NSFaceIDUsageDescription', // app lock
    ]) {
      expect(plist, contains('<key>$key</key>'), reason: key);
    }
  });

  test('calls keep their audio in the background; no VoIP push mode', () {
    expect(plist, contains('<string>audio</string>'));
    expect(plist, contains('<string>remote-notification</string>'));
    // PushKit/VoIP is only allowed for real incoming calls reported to
    // CallKit; ElliMate meetings are joined, not rung.
    expect(plist, isNot(contains('<string>voip</string>')));
  });

  test('permission_handler is compiled with the permissions in use', () {
    for (final m in ['PERMISSION_MICROPHONE=1', 'PERMISSION_CAMERA=1', 'PERMISSION_NOTIFICATIONS=1']) {
      expect(podfile, contains(m), reason: m);
    }
  });

  test('deployment target is iOS 13 everywhere (LiveKit, Firebase minimum)', () {
    expect(podfile, contains("platform :ios, '13.0'"));
    final targets = RegExp(r'IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);')
        .allMatches(pbx)
        .map((m) => m.group(1))
        .toSet();
    expect(targets, {'13.0'});
  });

  test('invitation scheme is registered', () {
    expect(plist, contains('<string>ellimate</string>'));
  });

  test('Android-only call code is guarded on other platforms', () {
    final svc = File('lib/features/meetings/call/ongoing_call_service.dart')
        .readAsStringSync();
    expect(svc, contains('defaultTargetPlatform == TargetPlatform.android'));
    expect(svc, contains('!kIsWeb'));
    // No dart:io Platform checks that would break the web build.
    expect(svc, isNot(contains("import 'dart:io'")));
  });

  test('the meeting screen starts and stops the ongoing-call service', () {
    final room = File('lib/features/meetings/presentation/meeting_room_screen.dart')
        .readAsStringSync();
    expect(room, contains('OngoingCallService.start('));
    expect(RegExp(r'OngoingCallService\.stop\(\)').allMatches(room).length,
        greaterThanOrEqualTo(2)); // leave/teardown and server disconnect
    expect(room, contains('didChangeAppLifecycleState'));
    // Minimising pauses only the camera; it does not leave the call.
    final lifecycle = RegExp(r'void didChangeAppLifecycleState[\s\S]*?\n  }\n')
        .firstMatch(room)!
        .group(0)!;
    expect(lifecycle, isNot(contains('_leave')));
    expect(lifecycle, isNot(contains('disconnect')));
  });
}
