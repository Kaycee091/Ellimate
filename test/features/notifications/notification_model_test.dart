import 'package:ellimate/core/utils/date_time_utils.dart';
import 'package:ellimate/shared/models/notification_preference.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _row({Object? push, String type = 'chat'}) => {
      'id': 'n1',
      'user_id': 'u1',
      'type': type,
      'title': 'Ada',
      'message': 'Dinner at 8',
      'is_read': false,
      'created_at': '2026-12-05T14:05:00Z',
      'data': {'route': '/chat', 'apartment_id': 'a1'},
      if (push != null) 'push': push,
    };

void main() {
  group('push flag (migration 010)', () {
    test('push off is kept for the in-app list but marked', () {
      final n = AppNotification.fromJson(_row(push: false));
      expect(n.push, isFalse);
      expect(n.title, 'Ada');
      expect(n.isRead, isFalse);
    });

    test('push on, or rows from before 010, may alert the phone', () {
      expect(AppNotification.fromJson(_row(push: true)).push, isTrue);
      expect(AppNotification.fromJson(_row()).push, isTrue);
    });

    test('copyWith keeps the push flag (mark as read)', () {
      final n = AppNotification.fromJson(_row(push: false));
      final read = n.copyWith(isRead: true);
      expect(read.isRead, isTrue);
      expect(read.push, isFalse);
    });
  });

  test('every notification type has a category label', () {
    const expected = {
      'chat': 'Chat',
      'update': 'Updates',
      'poll': 'Polls',
      'meeting': 'Meetings',
      'chore': 'Chores',
      'laundry': 'Laundry',
      'expense': 'Expenses',
      'system': 'Apartment',
      'general': 'General',
    };
    expected.forEach((type, label) {
      expect(AppNotification.fromJson(_row(type: type)).categoryLabel, label);
    });
    expect(notificationCategoryLabel('something-new'), 'General');
  });

  group('date and time on the Notifications page', () {
    final now = DateTime(2026, 12, 5, 18, 0);

    test('today and yesterday', () {
      expect(
          DateTimeUtils.formatNotificationStamp(DateTime(2026, 12, 5, 15, 5),
              now: now),
          'Today, 3:05 PM');
      expect(
          DateTimeUtils.formatNotificationStamp(DateTime(2026, 12, 4, 9, 0),
              now: now),
          'Yesterday, 9:00 AM');
    });

    test('earlier this year and another year', () {
      expect(
          DateTimeUtils.formatNotificationStamp(DateTime(2026, 12, 1, 15, 5),
              now: now),
          'Tue 1 Dec, 3:05 PM');
      expect(
          DateTimeUtils.formatNotificationStamp(DateTime(2025, 12, 1, 15, 5),
              now: now),
          '1 Dec 2025, 3:05 PM');
    });

    test('just after midnight is "Today", not hours ago', () {
      expect(
          DateTimeUtils.formatNotificationStamp(DateTime(2026, 12, 5, 0, 1),
              now: now),
          'Today, 12:01 AM');
    });
  });
}
