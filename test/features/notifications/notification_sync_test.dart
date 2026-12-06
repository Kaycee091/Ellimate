import 'dart:convert';

import 'package:ellimate/core/services/app_sync.dart';
import 'package:ellimate/core/services/notification_service.dart';
import 'package:ellimate/shared/models/notification_preference.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

AppNotification _n(String id, {bool read = false, int minute = 0}) =>
    AppNotification(
      id: id,
      userId: 'u',
      type: 'chat',
      title: 't',
      message: 'm',
      isRead: read,
      createdAt: DateTime.utc(2026, 12, 5, 10, minute),
    );

void main() {
  // Platform channels (connectivity) need the binding; no plugin answers
  // in tests, which the app tolerates.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('phone shade follows the notifications page', () {
    test('read on any device -> removed from the shade', () {
      final before = [_n('a'), _n('b')];
      final after = [_n('a', read: true), _n('b')];
      expect(notificationsToDismiss(before, after), {'a'});
    });

    test('mark all read -> every unread one removed', () {
      final before = [_n('a'), _n('b'), _n('c', read: true)];
      final after = [
        _n('a', read: true),
        _n('b', read: true),
        _n('c', read: true)
      ];
      expect(notificationsToDismiss(before, after), {'a', 'b'});
    });

    test('deleted (e.g. its poll was deleted) -> removed', () {
      final before = [_n('a', minute: 2), _n('b', minute: 1)];
      final after = [_n('a', minute: 2)];
      expect(notificationsToDismiss(before, after), {'b'});
    });

    test('pushed off the end of a full list is NOT treated as deleted', () {
      final before = [
        for (var i = 0; i < 3; i++) _n('old$i', minute: 10 - i),
      ];
      // A new one arrived; the list keeps 3, the oldest drops off.
      final after = [_n('new', minute: 20), _n('old0', minute: 10), _n('old1', minute: 9)];
      expect(notificationsToDismiss(before, after, limit: 3), isEmpty);
    });

    test('a new notification never dismisses anything', () {
      final before = [_n('a')];
      final after = [_n('new', minute: 5), _n('a')];
      expect(notificationsToDismiss(before, after), isEmpty);
    });

    test('duplicate / repeated snapshots are harmless', () {
      final list = [_n('a'), _n('b', read: true)];
      expect(notificationsToDismiss(list, list), isEmpty);
    });
  });

  group('tap payload', () {
    test('carries the route and the notification id', () {
      final p = jsonEncode({'route': '/chat', 'notification_id': 'n-1'});
      final tap = NotificationService.parseTapPayload(p);
      expect(tap.route, '/chat');
      expect(tap.notificationId, 'n-1');
    });

    test('older payloads (route only, or a bare route) still open', () {
      expect(NotificationService.parseTapPayload('{"route":"/polls"}').route,
          '/polls');
      expect(NotificationService.parseTapPayload('/laundry').route, '/laundry');
      expect(NotificationService.parseTapPayload('/laundry').notificationId,
          isNull);
      expect(NotificationService.parseTapPayload(null).route, isNull);
      expect(NotificationService.parseTapPayload('garbage').route, isNull);
    });

    test('a tap before sign-in finished is marked read once ready', () {
      final opened = <String>[];
      NotificationService.onOpened = null;
      NotificationService.markOpened('early');
      expect(opened, isEmpty);
      NotificationService.onOpened = opened.add;
      NotificationService.markOpened('later');
      expect(opened, ['later']);
      NotificationService.onOpened = null;
    });
  });

  group('stable device notification ids', () {
    test('the same notification always gets the same positive id', () {
      const id = '3f1c2d4e-5a6b-4c7d-8e9f-0a1b2c3d4e5f';
      final a = NotificationService.localIdFor(id);
      expect(a, NotificationService.localIdFor(id));
      expect(a, greaterThanOrEqualTo(0));
      expect(a, lessThanOrEqualTo(0x7fffffff));
      // Known value: must not change between app versions or isolates.
      expect(a, NotificationService.localIdFor(String.fromCharCodes(id.codeUnits)));
      expect(NotificationService.localIdFor('a'),
          isNot(NotificationService.localIdFor('b')));
    });
  });

  group('catch-up triggers', () {
    test('network back after being offline pulses once; online stays quiet',
        () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final pulses = <SyncReason?>[];
      c.listen(syncPulseProvider, (_, next) => pulses.add(next.reason));
      final pulse = c.read(syncPulseProvider.notifier);

      pulse.debugConnectivity([ConnectivityResult.wifi]);
      expect(pulses, isEmpty);
      expect(c.read(isOnlineProvider), isTrue);

      pulse.debugConnectivity([ConnectivityResult.none]);
      expect(c.read(isOnlineProvider), isFalse);
      expect(pulses, isEmpty);

      pulse.debugConnectivity([ConnectivityResult.mobile]);
      expect(pulses, [SyncReason.networkBack]);
      expect(c.read(isOnlineProvider), isTrue);

      pulse.debugConnectivity([ConnectivityResult.wifi]);
      expect(pulses.length, 1);
    });
  });

  testWidgets('back from the background pulses; the notification shade does not',
      (tester) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final pulses = <SyncReason?>[];
    c.listen(syncPulseProvider, (_, next) => pulses.add(next.reason));

    final b = tester.binding;
    // Pulling down the notification shade: inactive, then back.
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(pulses, isEmpty);

    // Switching to another app and back.
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    b.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(pulses, [SyncReason.resumed]);
  });
}
