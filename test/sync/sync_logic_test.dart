import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:ellimate/core/services/sync_logic.dart';

void main() {
  const me = 'user-me';

  Set<SyncTopic> topics(String table, String event,
          {Map<String, dynamic> newRecord = const {},
          Map<String, dynamic> oldRecord = const {},
          String? myMembershipId}) =>
      topicsForChange(
        table: table,
        event: event,
        newRecord: newRecord,
        oldRecord: oldRecord,
        userId: me,
        myMembershipId: myMembershipId,
      );

  group('topicsForChange', () {
    test('every live feature table maps to its data', () {
      expect(topics('laundry_bookings', 'INSERT'), {SyncTopic.laundry});
      expect(topics('laundry_bookings', 'DELETE'), {SyncTopic.laundry});
      for (final t in ['chores', 'chore_assignees', 'chore_completions']) {
        expect(topics(t, 'UPDATE'), {SyncTopic.chores}, reason: t);
      }
      expect(topics('chore_categories', 'INSERT'),
          {SyncTopic.choreCategories, SyncTopic.chores});
      expect(topics('apartment_updates', 'DELETE'), {SyncTopic.updates});
      for (final t in ['expenses', 'expense_shares', 'expense_payments']) {
        expect(topics(t, 'UPDATE'), {SyncTopic.expenses}, reason: t);
      }
      expect(topics('poll_categories', 'INSERT'), {SyncTopic.pollCategories});
      expect(topics('notification_preferences', 'UPDATE'),
          {SyncTopic.notificationPrefs});
      expect(topics('user_settings', 'UPDATE'),
          {SyncTopic.readReceiptsSetting});
    });

    test('unknown tables change nothing', () {
      expect(topics('something_else', 'INSERT'), isEmpty);
    });

    test('a roommate joining reloads roommates, not my membership', () {
      expect(
        topics('apartment_members', 'INSERT',
            newRecord: {'user_id': 'someone-else'}),
        {SyncTopic.roommates, SyncTopic.invite},
      );
    });

    test('my own role change reloads my membership (takes effect at once)',
        () {
      expect(
        topics('apartment_members', 'UPDATE',
            newRecord: {'user_id': me, 'role': 'member'}),
        contains(SyncTopic.membership),
      );
    });

    test('my membership row deleted (removed by admin) reloads membership',
        () {
      expect(
        topics('apartment_members', 'DELETE',
            oldRecord: {'id': 'm-1'}, myMembershipId: 'm-1'),
        contains(SyncTopic.membership),
      );
    });

    test('someone else removed does not reload my membership', () {
      expect(
        topics('apartment_members', 'DELETE',
            oldRecord: {'id': 'm-2'}, myMembershipId: 'm-1'),
        isNot(contains(SyncTopic.membership)),
      );
    });

    test('a deletion while my membership id is unknown is treated as mine',
        () {
      expect(
        topics('apartment_members', 'DELETE', oldRecord: {'id': 'm-2'}),
        contains(SyncTopic.membership),
      );
    });

    test('role and ownership activity reloads membership', () {
      for (final action in [
        'ownership_transferred',
        'admin_promoted',
        'admin_demoted',
        'member_removed',
        'member_left',
      ]) {
        expect(
          topics('apartment_activity', 'INSERT', newRecord: {'action': action}),
          contains(SyncTopic.membership),
          reason: action,
        );
      }
      expect(
        topics('apartment_activity', 'INSERT',
            newRecord: {'action': 'member_joined'}),
        isNot(contains(SyncTopic.membership)),
      );
    });

    test('invitation activity reloads the invitation', () {
      for (final action in [
        'invite_sharing_changed',
        'invite_regenerated',
        'invite_revoked',
      ]) {
        expect(
          topics('apartment_activity', 'INSERT', newRecord: {'action': action}),
          contains(SyncTopic.invite),
          reason: action,
        );
      }
    });

    test('apartment settings changed / apartment deleted', () {
      expect(topics('apartments', 'UPDATE'),
          {SyncTopic.apartment, SyncTopic.invite});
      expect(topics('apartments', 'DELETE'), contains(SyncTopic.membership));
    });
  });

  group('SyncBatcher', () {
    test('a burst of events flushes once with every topic', () async {
      final flushed = <Set<SyncTopic>>[];
      final b = SyncBatcher(flushed.add,
          delay: const Duration(milliseconds: 30));
      b.add({SyncTopic.chores});
      b.add({SyncTopic.chores}); // duplicate event
      b.add({SyncTopic.laundry});
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(flushed, [
        {SyncTopic.chores, SyncTopic.laundry}
      ]);
    });

    test('flushNow delivers immediately; close drops pending', () async {
      final flushed = <Set<SyncTopic>>[];
      final b = SyncBatcher(flushed.add,
          delay: const Duration(milliseconds: 30));
      b.add({SyncTopic.updates});
      b.flushNow();
      expect(flushed, [
        {SyncTopic.updates}
      ]);
      b.add({SyncTopic.expenses});
      b.close();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(flushed.length, 1);
      b.add({SyncTopic.expenses}); // ignored after close
      b.flushNow();
      expect(flushed.length, 1);
    });

    test('empty topic sets never flush', () async {
      var calls = 0;
      final b = SyncBatcher((_) => calls++,
          delay: const Duration(milliseconds: 10));
      b.add(const {});
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(calls, 0);
    });
  });

  group('ReconnectBackoff', () {
    test('doubles up to the cap, with bounded jitter, and resets', () {
      final b = ReconnectBackoff(
        base: const Duration(seconds: 1),
        max: const Duration(seconds: 30),
        random: math.Random(1),
      );
      final waits = List.generate(8, (_) => b.next().inMilliseconds);
      const nominal = [1000, 2000, 4000, 8000, 16000, 30000, 30000, 30000];
      for (var i = 0; i < waits.length; i++) {
        expect(waits[i], greaterThanOrEqualTo((nominal[i] * 0.8).floor()));
        expect(waits[i], lessThanOrEqualTo((nominal[i] * 1.2).ceil()));
      }
      b.reset();
      expect(b.next().inMilliseconds, lessThanOrEqualTo(1200));
    });

    test('never overflows after many failures', () {
      final b = ReconnectBackoff(random: math.Random(2));
      for (var i = 0; i < 200; i++) {
        expect(b.next().inMilliseconds, lessThanOrEqualTo(36000));
      }
    });
  });

  group('Throttle', () {
    test('lets one call through per window', () {
      var now = DateTime(2026, 1, 1);
      final t = Throttle(const Duration(seconds: 3), clock: () => now);
      expect(t.allow(), isTrue);
      expect(t.allow(), isFalse);
      now = now.add(const Duration(seconds: 2));
      expect(t.allow(), isFalse);
      now = now.add(const Duration(seconds: 2));
      expect(t.allow(), isTrue);
    });
  });

  test('timers do not leak after close', () async {
    final b = SyncBatcher((_) => fail('must not flush'),
        delay: const Duration(milliseconds: 5));
    b.add({SyncTopic.chores});
    b.close();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    unawaited(Future<void>.value());
  });
}
