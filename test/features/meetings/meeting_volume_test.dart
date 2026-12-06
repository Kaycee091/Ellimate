import 'package:ellimate/core/services/meeting_volume.dart';
import 'package:ellimate/features/meetings/presentation/meeting_room_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records every gain the controller sets, per track.
class _Recorder {
  final calls = <(String, double)>[];
  Future<void> apply(Object track, double gain) async =>
      calls.add((track as String, gain));
  List<double> of(String t) => [for (final c in calls) if (c.$1 == t) c.$2];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('levels', () {
    test('100 % is unchanged, 150 % is 1.5×, 200 % is 2× (+6 dB)', () {
      expect(meetingGain(100), 1.0);
      expect(meetingGain(150), 1.5);
      expect(meetingGain(200), 2.0);
      expect(meetingGainDb(100), closeTo(0, 1e-9));
      expect(meetingGainDb(150), closeTo(3.52, 0.01));
      expect(meetingGainDb(200), closeTo(6.02, 0.01));
    });

    test('values snap to 10 % steps and stay within 100–200 %', () {
      expect(clampMeetingVolume(154), 150);
      expect(clampMeetingVolume(156), 160);
      expect(clampMeetingVolume(20), 100);
      expect(clampMeetingVolume(900), 200);
      expect(meetingGain(500), 2.0, reason: 'never above 2×');
      expect(meetingVolumeDefault, 100);
    });

    test('a change is a short fade that ends exactly on the target', () {
      final up = gainRamp(1.0, 2.0);
      expect(up.length, 6);
      expect(up.last, 2.0);
      for (var i = 1; i < up.length; i++) {
        expect(up[i], greaterThan(up[i - 1]));
        expect(up[i] - up[i - 1], lessThanOrEqualTo(0.17));
      }
      expect(gainRamp(2.0, 1.0).last, 1.0);
      expect(gainRamp(1.5, 1.5), [1.5]);
    });
  });

  group('received tracks', () {
    testWidgets('at 100 % nothing is changed (normal playback as before)',
        (tester) async {
      final r = _Recorder();
      final c = RemoteGainController(apply: r.apply);
      addTearDown(c.dispose);
      c.attach('a', 'a');
      c.attach('b', 'b');
      await tester.pump(const Duration(seconds: 1));
      expect(r.calls, isEmpty);
    });

    testWidgets('150 % and 200 % reach every remote voice, with a fade',
        (tester) async {
      final r = _Recorder();
      final c = RemoteGainController(apply: r.apply);
      addTearDown(c.dispose);
      c.attach('a', 'a');
      c.attach('b', 'b');
      c.setTarget(meetingGain(150));
      await tester.pump(const Duration(seconds: 1));
      expect(c.applied, {'a': 1.5, 'b': 1.5});
      expect(r.of('a').length, greaterThan(1), reason: 'faded, not one jump');

      r.calls.clear();
      c.setTarget(meetingGain(200));
      await tester.pump(const Duration(seconds: 1));
      expect(c.applied, {'a': 2.0, 'b': 2.0});
      expect(r.of('a').first, greaterThan(1.5));
      expect(r.of('a').last, 2.0);
      expect(r.calls.every((c) => c.$2 <= 2.0), isTrue);

      // Back to normal.
      c.setTarget(meetingGain(100));
      await tester.pump(const Duration(seconds: 1));
      expect(c.applied, {'a': 1.0, 'b': 1.0});
      expect(r.of('b').last, 1.0);
    });

    testWidgets('the gain never stacks when a track is reported again',
        (tester) async {
      final r = _Recorder();
      final c = RemoteGainController(apply: r.apply);
      addTearDown(c.dispose);
      c.setTarget(2.0);
      c.attach('a', 'a');
      await tester.pump(const Duration(seconds: 1));
      final n = r.calls.length;
      c.attach('a', 'a'); // same track again (e.g. second subscription event)
      c.setTarget(2.0); // same level again
      await tester.pump(const Duration(seconds: 1));
      expect(r.calls.length, n, reason: 'no repeated or multiplied gain');
      expect(r.calls.map((e) => e.$2).reduce((a, b) => a > b ? a : b), 2.0);
    });

    testWidgets('after a reconnect the re-created track gets the level again',
        (tester) async {
      final r = _Recorder();
      final c = RemoteGainController(apply: r.apply);
      addTearDown(c.dispose);
      c.setTarget(1.8);
      c.attach('old', 'old');
      await tester.pump(const Duration(seconds: 1));
      c.detachAll(); // disconnected
      c.attach('new', 'new'); // same person, new native track
      await tester.pump(const Duration(seconds: 1));
      expect(c.applied, {'new': 1.8});
      expect(r.of('new').last, 1.8);
      expect(r.of('new').every((g) => g <= 1.8), isTrue);
    });

    testWidgets('a voice that leaves mid-fade is not touched again',
        (tester) async {
      final r = _Recorder();
      final c = RemoteGainController(apply: r.apply);
      addTearDown(c.dispose);
      c.attach('a', 'a');
      c.attach('b', 'b');
      c.setTarget(2.0);
      await tester.pump(const Duration(milliseconds: 50));
      c.detach('b');
      final before = r.of('b').length;
      await tester.pump(const Duration(seconds: 1));
      expect(r.of('b').length, before);
      expect(c.applied, {'a': 2.0});
    });

    test('only received tracks are ever changed (never the microphone)', () async {
      // Anything that is not a RemoteAudioTrack is ignored.
      await applyRemoteTrackGain('local-mic', 2.0);
      await applyRemoteTrackGain(Object(), 2.0);
    });
  });

  group('setting', () {
    test('starts at 100 %, is saved on the phone and read back', () async {
      SharedPreferences.setMockInitialValues({});
      final c1 = ProviderContainer();
      expect(c1.read(meetingVolumeProvider), 100);
      await c1.read(meetingVolumeProvider.notifier).set(173);
      expect(c1.read(meetingVolumeProvider), 170);
      c1.dispose();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(meetingVolumePrefKey), 170);

      final c2 = ProviderContainer();
      addTearDown(c2.dispose);
      c2.read(meetingVolumeProvider);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(c2.read(meetingVolumeProvider), 170);
      await c2.read(meetingVolumeProvider.notifier).reset();
      expect(c2.read(meetingVolumeProvider), 100);
    });

    testWidgets('the control shows the percentage, goes to 200 % and resets',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: Padding(padding: EdgeInsets.all(16), child: MeetingVolumeControl())),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Normal volume.'), findsOneWidget);

      // Drag the slider all the way right.
      await tester.drag(find.byKey(const ValueKey('meeting-volume-slider')), const Offset(800, 0));
      await tester.pumpAndSettle();
      expect(container.read(meetingVolumeProvider), 200);
      expect(find.text('200%'), findsOneWidget);
      expect(find.textContaining('+6.0 dB'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('meeting-volume-reset')));
      await tester.pumpAndSettle();
      expect(container.read(meetingVolumeProvider), 100);
      expect(find.text('100%'), findsOneWidget);
    });
  });
}
