import 'dart:async';

import 'package:ellimate/core/services/meeting_start_alert.dart';
import 'package:ellimate/core/services/notification_service.dart';
import 'package:ellimate/features/meetings/presentation/meeting_start_alert_host.dart';
import 'package:ellimate/shared/models/meeting.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Meeting _meeting(String status) => Meeting.fromJson({
      'id': 'm1',
      'apartment_id': 'a1',
      'host_id': 'h1',
      'title': 'Rent talk',
      'kind': 'voice',
      'audience': 'all',
      'status': status,
      'created_at': '2026-12-05T10:00:00Z',
      'updated_at': '2026-12-05T10:00:00Z',
      'started_at': '2026-12-05T10:00:00Z',
    });

const _alert = MeetingStartAlert(
  meetingId: 'm1',
  heading: 'Ada started the meeting',
  body: 'Rent talk is live. Tap to join.',
  notificationId: 'n1',
  meetingTitle: 'Rent talk',
  kind: 'voice',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('meetingStartFrom', () {
    test('reads a start alert from a database notification', () {
      final a = meetingStartFrom(
        type: 'meeting',
        data: {
          'event': 'meeting_started',
          'meeting_id': 'm1',
          'meeting_title': 'Rent talk',
          'meeting_kind': 'video',
          'route': '/meetings/m1',
        },
        title: 'Ada started the meeting',
        body: 'Rent talk is live.',
        notificationId: 'n1',
      )!;
      expect(a.meetingId, 'm1');
      expect(a.meetingTitle, 'Rent talk');
      expect(a.isVideo, isTrue);
      expect(a.route, '/meetings/m1');
      expect(a.notificationId, 'n1');
    });

    test('reads FCM data (string values, no title/kind)', () {
      final a = meetingStartFrom(
        type: 'meeting',
        data: {'event': 'meeting_started', 'meeting_id': 'm1', 'route': '/meetings/m1'},
        title: 'Ada started the meeting',
        body: '',
        notificationId: '',
      )!;
      expect(a.notificationId, isNull);
      expect(a.isVideo, isFalse);
    });

    test('scheduled, reminder, cancelled and other types do not ring', () {
      for (final data in <Map<String, dynamic>?>[
        {'meeting_id': 'm1', 'route': '/meetings/m1'},
        {'event': 'something_else', 'meeting_id': 'm1'},
        {'event': 'meeting_started'},
        null,
      ]) {
        expect(
            meetingStartFrom(type: 'meeting', data: data, title: 't', body: 'b'),
            isNull,
            reason: '$data');
      }
      expect(
          meetingStartFrom(
              type: 'chat',
              data: {'event': 'meeting_started', 'meeting_id': 'm1'},
              title: 't',
              body: 'b'),
          isNull);
    });
  });

  group('MeetingRingGuard', () {
    test('rings once per meeting', () {
      final g = MeetingRingGuard();
      expect(g.claim('m1'), isTrue);
      expect(g.claim('m1'), isFalse);
      expect(g.claim('m2'), isTrue);
    });

    test('survives a restart (export / load) and stays bounded', () {
      final g = MeetingRingGuard(capacity: 3);
      for (final id in ['a', 'b', 'c', 'd']) {
        g.claim(id);
      }
      expect(g.export(), ['b', 'c', 'd']);
      final again = MeetingRingGuard(capacity: 3)..load(g.export());
      expect(again.claim('d'), isFalse);
      expect(again.claim('a'), isTrue);
    });

    test('tracks and releases the shade notifications of a meeting', () {
      final g = MeetingRingGuard()
        ..track('m1', 'n1')
        ..track('m1', 'n2');
      expect(g.release('m1'), {'n1', 'n2'});
      expect(g.release('m1'), isEmpty);
    });
  });

  group('checkMeetingForJoin', () {
    test('live joins; ended, cancelled, scheduled and missing do not', () {
      expect(checkMeetingForJoin(_meeting('live')), MeetingOpenCheck.join);
      expect(checkMeetingForJoin(_meeting('ended')), MeetingOpenCheck.ended);
      expect(checkMeetingForJoin(_meeting('cancelled')), MeetingOpenCheck.ended);
      expect(checkMeetingForJoin(_meeting('scheduled')), MeetingOpenCheck.notStarted);
      expect(checkMeetingForJoin(null), MeetingOpenCheck.notAvailable);
      expect(meetingOpenMessage(MeetingOpenCheck.notAvailable), contains('no longer available'));
      expect(meetingOpenMessage(MeetingOpenCheck.ended), contains('already ended'));
    });
  });

  group('NotificationService.handleMeetingStart', () {
    test('raises the in-app alert once per meeting, even if it arrives twice',
        () async {
      SharedPreferences.setMockInitialValues({});
      final seen = <String>[];
      final sub = NotificationService.meetingStarts.listen((a) => seen.add(a.meetingId));
      addTearDown(sub.cancel);
      const a = MeetingStartAlert(meetingId: 'guard-test-1', heading: 'h', body: 'b');
      expect(await NotificationService.handleMeetingStart(a, showOnDevice: false), isTrue);
      // Same start again (Realtime + FCM, reconnect):
      expect(await NotificationService.handleMeetingStart(a, showOnDevice: false), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(seen, ['guard-test-1']);
      // Remembered on the phone for the next app start.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('meeting_ring_guard'), contains('guard-test-1'));
    });

    test('silencing tells the in-app alert to close', () async {
      final closed = <String>[];
      final sub = NotificationService.meetingSilenced.listen(closed.add);
      addTearDown(sub.cancel);
      await NotificationService.silenceMeetingStart('guard-test-1');
      await Future<void>.delayed(Duration.zero);
      expect(closed, ['guard-test-1']);
    });
  });

  group('in-app alert', () {
    late StreamController<MeetingStartAlert> alerts;
    late StreamController<String> silenced;
    late List<String> opened;
    late List<String> silencedCalls;
    Meeting? serverMeeting;
    final navKey = GlobalKey<NavigatorState>();

    setUp(() {
      alerts = StreamController<MeetingStartAlert>.broadcast();
      silenced = StreamController<String>.broadcast();
      opened = [];
      silencedCalls = [];
      serverMeeting = _meeting('live');
    });
    tearDown(() {
      alerts.close();
      silenced.close();
    });

    Future<void> pumpHost(WidgetTester tester) async {
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          navigatorKey: navKey,
          builder: (context, child) => MeetingStartAlertHost(
            navigatorKey: navKey,
            alerts: alerts.stream,
            silenced: silenced.stream,
            fetchMeeting: (id) async => serverMeeting,
            open: opened.add,
            silence: (a) async => silencedCalls.add(a.meetingId),
            child: child!,
          ),
          home: const Scaffold(body: Text('Home')),
        ),
      ));
    }

    testWidgets('shows who started which meeting, with Join and Dismiss',
        (tester) async {
      await pumpHost(tester);
      alerts.add(_alert);
      await tester.pumpAndSettle();
      expect(find.text('Ada started the meeting'), findsOneWidget);
      expect(find.text('Rent talk'), findsOneWidget);
      expect(find.text('Voice meeting · live now'), findsOneWidget);
      expect(find.text('Join'), findsOneWidget);
      expect(find.text('Dismiss'), findsOneWidget);
    });

    testWidgets('Join silences and opens the call after the server check',
        (tester) async {
      await pumpHost(tester);
      alerts.add(_alert);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join'));
      await tester.pumpAndSettle();
      expect(silencedCalls, ['m1']);
      expect(opened, ['/meetings/m1/room']);
      expect(find.text('Ada started the meeting'), findsNothing);
    });

    testWidgets('Dismiss silences and opens nothing', (tester) async {
      await pumpHost(tester);
      alerts.add(_alert);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(silencedCalls, ['m1']);
      expect(opened, isEmpty);
    });

    testWidgets('ended meeting: explains instead of opening', (tester) async {
      serverMeeting = _meeting('ended');
      await pumpHost(tester);
      alerts.add(_alert);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.text('This meeting has already ended.'), findsOneWidget);
    });

    testWidgets('no longer allowed: explains instead of opening', (tester) async {
      serverMeeting = null;
      await pumpHost(tester);
      alerts.add(_alert);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.text('This meeting is no longer available to you.'), findsOneWidget);
    });

    testWidgets('joining from elsewhere closes the alert', (tester) async {
      await pumpHost(tester);
      alerts.add(_alert);
      await tester.pumpAndSettle();
      silenced.add('m1');
      await tester.pumpAndSettle();
      expect(find.text('Ada started the meeting'), findsNothing);
      expect(find.text('Home'), findsOneWidget);
      expect(opened, isEmpty);
    });

    testWidgets('a newer meeting start replaces the open alert', (tester) async {
      await pumpHost(tester);
      alerts.add(_alert);
      await tester.pumpAndSettle();
      alerts.add(const MeetingStartAlert(
          meetingId: 'm2', heading: 'Bo started the meeting', body: '',
          meetingTitle: 'Movie night', kind: 'video'));
      await tester.pumpAndSettle();
      expect(find.text('Ada started the meeting'), findsNothing);
      expect(find.text('Bo started the meeting'), findsOneWidget);
      expect(find.text('Video meeting · live now'), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget);
    });
  });
}
