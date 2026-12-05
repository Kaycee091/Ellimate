import 'package:ellimate/features/chores/data/chores_repository.dart';
import 'package:ellimate/shared/models/chat_message.dart';
import 'package:ellimate/shared/models/chore.dart';
import 'package:ellimate/shared/models/notification_preference.dart';
import 'package:ellimate/shared/models/roommate_profile.dart';
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_test/flutter_test.dart';

const _baseJson = <String, dynamic>{
  'id': 'c9',
  'apartment_id': 'a1',
  'series_id': 's9',
  'title': 'Dishes',
  'category': 'washing_dishes',
  'due_date': '2026-12-05',
  'recurrence': 'none',
  'status': 'pending',
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T10:00:00Z',
};

Chore _chore({
  String date = '2026-12-05',
  String? time,
  String status = 'pending',
  String? assignedTo = 'bob',
  String recurrence = 'none',
}) {
  return Chore.fromJson({
    'id': 'c1',
    'apartment_id': 'a1',
    'series_id': 's1',
    'title': 'Clean kitchen',
    'description': null,
    'category': 'kitchen_cleaning',
    'assigned_to': assignedTo,
    'created_by': 'ada',
    'due_date': date,
    'due_time': time,
    'recurrence': recurrence,
    'status': status,
    'completed_at': status == 'completed' ? '2026-12-04T10:00:00Z' : null,
    'completed_by': status == 'completed' ? 'bob' : null,
    'created_at': '2026-12-01T10:00:00Z',
    'updated_at': '2026-12-01T10:00:00Z',
  });
}

void main() {
  group('Chore', () {
    test('parses enums, date and time', () {
      final c = _chore(time: '18:30:00', recurrence: 'weekly');
      expect(c.category, ChoreCategory.kitchenCleaning);
      expect(c.recurrence, ChoreRecurrence.weekly);
      expect(c.dueDate, DateTime(2026, 12, 5));
      expect(c.dueTime, const TimeOfDay(hour: 18, minute: 30));
      expect(c.isCompleted, isFalse);
    });

    test('unknown values fall back safely', () {
      final c = Chore.fromJson({
        'id': 'c2',
        'apartment_id': 'a1',
        'title': 'X',
        'category': 'gardening',
        'due_date': '2026-12-05',
        'recurrence': 'yearly',
        'status': 'pending',
        'created_at': '2026-12-01T10:00:00Z',
        'updated_at': '2026-12-01T10:00:00Z',
      });
      expect(c.category, ChoreCategory.other);
      expect(c.recurrence, ChoreRecurrence.none);
      expect(c.seriesId, 'c2');
    });

    test('without a time it is overdue only after the due day ends', () {
      final c = _chore();
      expect(c.isOverdue(DateTime(2026, 12, 5, 23, 59)), isFalse);
      expect(c.isOverdue(DateTime(2026, 12, 6, 0, 1)), isTrue);
    });

    test('with a time it is overdue after that time', () {
      final c = _chore(time: '18:00:00');
      expect(c.isOverdue(DateTime(2026, 12, 5, 17, 59)), isFalse);
      expect(c.isOverdue(DateTime(2026, 12, 5, 18, 1)), isTrue);
    });

    test('completed chores are never overdue', () {
      final c = _chore(status: 'completed');
      expect(c.isOverdue(DateTime(2027, 1, 1)), isFalse);
      expect(c.completedBy, 'bob');
    });

    test('who may complete', () {
      final mine = _chore(assignedTo: 'bob');
      expect(mine.canComplete('bob', isAdmin: false), isTrue);
      expect(mine.canComplete('cara', isAdmin: false), isFalse);
      expect(mine.canComplete('ada', isAdmin: true), isTrue);

      final shared = _chore(assignedTo: null);
      expect(shared.isForEveryone, isTrue);
      expect(shared.canComplete('cara', isAdmin: false), isTrue);
    });

    test('several assignees from chore_assignees', () {
      final c = Chore.fromJson({
        ..._baseJson,
        'assigned_to': null,
        'chore_assignees': [
          {'user_id': 'cara'},
          {'user_id': 'bob'},
        ],
      });
      expect(c.assignees, ['bob', 'cara']);
      expect(c.isForEveryone, isFalse);
      expect(c.canComplete('bob', isAdmin: false), isTrue);
      expect(c.canComplete('cara', isAdmin: false), isTrue);
      expect(c.canComplete('dan', isAdmin: false), isFalse);

      // An empty embedded list means everyone, even if a stale column is set.
      final everyone = Chore.fromJson({
        ..._baseJson,
        'assigned_to': 'bob',
        'chore_assignees': <dynamic>[],
      });
      expect(everyone.isForEveryone, isTrue);
    });

    test('new categories, custom category and repeat interval', () {
      final c = Chore.fromJson({
        ..._baseJson,
        'category': 'custom',
        'custom_category_id': 'cat-1',
        'recurrence': 'weekly',
        'recurrence_interval': 2,
      });
      expect(c.category, ChoreCategory.custom);
      expect(c.customCategoryId, 'cat-1');
      expect(c.recurrenceInterval, 2);
      expect(c.recurrenceLabel, 'Every 2 weeks');
      expect(ChoreRecurrence.daily.label(1), 'Daily');
      expect(ChoreRecurrence.monthly.label(3), 'Every 3 months');
      expect(ChoreRecurrence.none.label(5), 'Does not repeat');
      expect(ChoreCategory.fromValue('washing_dishes'),
          ChoreCategory.washingDishes);
      expect(ChoreCategory.fromValue('laundry_area_cleaning'),
          ChoreCategory.laundryAreaCleaning);
      expect(ChoreCategory.builtIn, isNot(contains(ChoreCategory.custom)));
    });

    test('completion history entry', () {
      final h = ChoreCompletion.fromJson({
        'id': 'h1',
        'chore_id': null,
        'title': 'Bins',
        'due_date': '2026-12-02',
        'completed_by': 'bob',
        'completed_at': '2026-12-02T09:00:00Z',
        'undone_at': '2026-12-02T09:10:00Z',
      });
      expect(h.choreId, isNull);
      expect(h.wasUndone, isTrue);
      expect(h.dueDate, DateTime(2026, 12, 2));
    });

    test('save_chore parameters', () {
      final p = ChoresRepository.saveParams(
        apartmentId: 'a1',
        title: '  Dishes  ',
        description: '   ',
        category: ChoreCategory.washingDishes,
        assignees: ['bob', 'bob', 'cara'],
        dueDate: DateTime(2026, 12, 5),
        dueTime: const TimeOfDay(hour: 7, minute: 30),
        recurrence: ChoreRecurrence.none,
        recurrenceInterval: 4,
      );
      expect(p['p_title'], 'Dishes');
      expect(p['p_description'], isNull);
      expect(p['p_category'], 'washing_dishes');
      expect(p['p_assignees'], ['bob', 'cara']);
      expect(p['p_due_date'], '2026-12-05');
      expect(p['p_due_time'], '07:30:00');
      expect(p['p_recurrence_interval'], 1); // ignored when not repeating
      expect(p['p_chore_id'], isNull);

      final custom = ChoresRepository.saveParams(
        choreId: 'c1',
        apartmentId: 'a1',
        title: 'Balcony',
        category: ChoreCategory.other,
        customCategoryId: 'cat-1',
        dueDate: DateTime(2026, 12, 5),
        recurrence: ChoreRecurrence.daily,
        recurrenceInterval: 999,
      );
      expect(custom['p_category'], 'custom');
      expect(custom['p_custom_category_id'], 'cat-1');
      expect(custom['p_recurrence_interval'], 365);
      expect(custom['p_assignees'], isEmpty);
    });

    test('formats values for the database', () {
      expect(Chore.formatDate(DateTime(2026, 3, 7)), '2026-03-07');
      expect(Chore.formatTime(const TimeOfDay(hour: 9, minute: 5)), '09:05:00');
      expect(Chore.formatTime(null), isNull);
    });
  });

  group('ChatMessage', () {
    Map<String, dynamic> json(
            {String? edited, String? deleted, String msg = 'Hi'}) =>
        {
          'id': 'm1',
          'apartment_id': 'a1',
          'user_id': 'u1',
          'message': msg,
          'created_at': '2026-12-01T10:00:00Z',
          'edited_at': edited,
          'deleted_at': deleted,
        };

    test('plain message', () {
      final m = ChatMessage.fromJson(json());
      expect(m.isEdited, isFalse);
      expect(m.isDeleted, isFalse);
    });

    test('edited message', () {
      final m = ChatMessage.fromJson(json(edited: '2026-12-01T10:05:00Z'));
      expect(m.isEdited, isTrue);
    });

    test('deleted message has no text and is not shown as edited', () {
      final m = ChatMessage.fromJson(json(
        msg: '',
        edited: '2026-12-01T10:05:00Z',
        deleted: '2026-12-01T10:06:00Z',
      ));
      expect(m.isDeleted, isTrue);
      expect(m.isEdited, isFalse);
      expect(m.message, isEmpty);
    });
  });

  test('RoommateProfile parses the RPC result', () {
    final p = RoommateProfile.fromJson({
      'id': 'u1',
      'name': 'Bob',
      'email': 'bob@test.com',
      'avatar_url': '',
      'phone': null,
      'member_since': '2026-01-01T00:00:00Z',
      'role': 'member',
      'joined_at': '2026-02-01T00:00:00Z',
      'apartment_name': 'Flat A',
      'chores_pending': 2,
      'chores_completed': 5,
    });
    expect(p.avatarUrl, isNull); // empty url -> default avatar
    expect(p.phone, isNull);
    expect(p.isAdmin, isFalse);
    expect(p.choresCompleted, 5);
    expect(p.joinedAt, DateTime.utc(2026, 2, 1));
  });

  test('chores notification preference defaults to on', () {
    final p = NotificationPreference.fromJson({
      'id': 'p1',
      'user_id': 'u1',
      'created_at': '2026-12-01T10:00:00Z',
      'updated_at': '2026-12-01T10:00:00Z',
    });
    expect(p.chores, isTrue);
    expect(p.copyWith(chores: false).chores, isFalse);
  });
}
