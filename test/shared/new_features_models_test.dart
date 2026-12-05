import 'package:ellimate/shared/models/apartment_update.dart';
import 'package:ellimate/shared/models/chat_message.dart';
import 'package:ellimate/shared/models/expense.dart';
import 'package:ellimate/shared/models/poll.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('read receipts', () {
    final sent = DateTime.utc(2026, 12, 5, 10);
    final before = sent.subtract(const Duration(minutes: 1));
    final after = sent.add(const Duration(minutes: 1));

    test('no recipients is just sent', () {
      expect(receiptStateOf(sent, const [], const {}), ReceiptState.sent);
    });

    test('sent until every recipient received it', () {
      final r = {
        'b': ChatReceipt(userId: 'b', deliveredAt: after),
      };
      expect(receiptStateOf(sent, ['b', 'c'], r), ReceiptState.sent);
    });

    test('delivered once all received, read once all read', () {
      final delivered = {
        'b': ChatReceipt(userId: 'b', deliveredAt: after),
        'c': ChatReceipt(userId: 'c', deliveredAt: after, readAt: after),
      };
      expect(
          receiptStateOf(sent, ['b', 'c'], delivered), ReceiptState.delivered);
      final read = {
        'b': ChatReceipt(userId: 'b', deliveredAt: after, readAt: after),
        'c': ChatReceipt(userId: 'c', readAt: after), // read implies delivered
      };
      expect(receiptStateOf(sent, ['b', 'c'], read), ReceiptState.read);
    });

    test('older receipts do not count for a newer message', () {
      final r = {
        'b': ChatReceipt(userId: 'b', deliveredAt: before, readAt: before),
      };
      expect(receiptStateOf(sent, ['b'], r), ReceiptState.sent);
    });

    test('parses receipt rows', () {
      final r = ChatReceipt.fromJson({
        'user_id': 'b',
        'delivered_at': '2026-12-05T10:01:00Z',
        'read_at': null,
      });
      expect(r.delivered(sent), isTrue);
      expect(r.read(sent), isFalse);
    });
  });

  group('polls', () {
    Map<String, dynamic> row({
      String status = 'active',
      String? expires,
      Object? category = 'laundry',
    }) =>
        {
          'id': 'p1',
          'apartment_id': 'a1',
          'title': 'New washing powder?',
          'description': null,
          'category': category,
          'custom_category_id': null,
          'is_anonymous': true,
          'allow_vote_change': false,
          'results_visibility': 'after_vote',
          'status': status,
          'expires_at': expires,
          'total_votes': 3,
          'created_by': 'ada',
          'created_at': '2026-12-01T10:00:00Z',
          'poll_options': [
            {'id': 'o2', 'label': 'No', 'position': 1},
            {'id': 'o1', 'label': 'Yes', 'position': 0},
          ],
        };

    test('parses rows and sorts options', () {
      final p = Poll.fromJson(row());
      expect(p.category, PollCategory.laundry);
      expect(p.isAnonymous, isTrue);
      expect(p.allowVoteChange, isFalse);
      expect(p.resultsVisibility, ResultsVisibility.afterVote);
      expect(p.options.map((o) => o.label), ['Yes', 'No']);
      expect(p.updatedAt, p.createdAt);
    });

    test('unknown values fall back safely', () {
      final p = Poll.fromJson(row(category: 'whatever', status: 'weird')
        ..['results_visibility'] = null);
      expect(p.category, PollCategory.other);
      expect(p.status, PollStatus.draft);
      expect(p.resultsVisibility, ResultsVisibility.always);
    });

    test('custom category name comes from the join', () {
      final p = Poll.fromJson(row(category: 'custom')
        ..['custom_category_id'] = 'c1'
        ..['poll_categories'] = {'id': 'c1', 'name': 'Garden'});
      expect(p.categoryLabel, 'Garden');
    });

    test('expiry closes an active poll', () {
      final p = Poll.fromJson(row(expires: '2026-12-05T12:00:00Z'));
      final beforeEnd = DateTime.utc(2026, 12, 5, 11, 59);
      final atEnd = DateTime.utc(2026, 12, 5, 12);
      expect(p.isOpen(beforeEnd), isTrue);
      expect(p.isClosed(beforeEnd), isFalse);
      expect(p.isOpen(atEnd), isFalse);
      expect(p.isClosed(atEnd), isTrue);
      final draft =
          Poll.fromJson(row(status: 'draft', expires: '2026-01-01T00:00:00Z'));
      expect(draft.isClosed(atEnd), isFalse);
    });

    test('realtime row update keeps options and category name', () {
      final p = Poll.fromJson(row());
      final updated = p.mergeRow(row(status: 'closed')
        ..remove('poll_options')
        ..['total_votes'] = 4);
      expect(updated.status, PollStatus.closed);
      expect(updated.totalVotes, 4);
      expect(updated.options.length, 2);
    });

    test('results: shares, ties and hidden results', () {
      final r = PollResults.fromJson({
        'poll_id': 'p1',
        'total_votes': 4,
        'my_option_id': 'o1',
        'results_visible': true,
        'server_time': '2026-12-05T10:00:00Z',
        'options': [
          {'id': 'o1', 'label': 'Yes', 'position': 0, 'votes': 2},
          {'id': 'o2', 'label': 'No', 'position': 1, 'votes': 2},
          {'id': 'o3', 'label': 'Maybe', 'position': 2, 'votes': 0},
        ],
      });
      expect(r.hasVoted, isTrue);
      expect(r.share(r.options.first), 0.5);
      expect(r.leaders, {'o1', 'o2'});

      final hidden = PollResults.fromJson({
        'poll_id': 'p1',
        'total_votes': 4,
        'my_option_id': null,
        'results_visible': false,
        'options': [
          {'id': 'o1', 'label': 'Yes', 'position': 0, 'votes': null},
        ],
      });
      expect(hidden.hasVoted, isFalse);
      expect(hidden.leaders, isEmpty);
      expect(hidden.share(hidden.options.first), 0);
    });
  });

  group('expense contributions by member', () {
    Map<String, dynamic> expense(
            String id, List<Map<String, dynamic>> shares) =>
        {
          'id': id,
          'apartment_id': 'a1',
          'title': 'Bill $id',
          'category': 'other',
          'total_amount': '300.00',
          'currency': 'USD',
          'split_method': 'equal',
          'due_date': '2026-12-10',
          'created_by': 'ada',
          'created_at': '2026-12-01T10:00:00Z',
          'updated_at': '2026-12-01T10:00:00Z',
          'expense_shares': shares,
          'expense_payments': const [],
        };

    Map<String, dynamic> share(String user, String amount, String paid,
            [String pending = '0']) =>
        {
          'id': '$user-$amount',
          'user_id': user,
          'amount': amount,
          'percentage': null,
          'paid_amount': paid,
          'pending_amount': pending,
        };

    test('every member sees everyone\'s paid and owed amounts', () {
      final e1 = Expense.fromJson(expense('1', [
        share('ada', '100.00', '100.00'),
        share('bob', '100.00', '40.00', '60.00'),
        share('cara', '100.00', '0'),
      ]));
      final e2 = Expense.fromJson(expense('2', [
        share('ada', '100.00', '0'),
        share('bob', '100.00', '150.00'), // overpaid counts as its share
        share('cara', '100.00', '100.00'),
      ]));
      final t = ExpenseTotals.compute([e1, e2], 'cara')['USD']!;
      expect(t.memberShare['bob'], 20000);
      expect(t.memberPaid['bob'], 14000);
      expect(t.memberPending['bob'], 6000);
      expect(t.outstandingOf('ada'), 10000);
      expect(t.outstandingOf('bob'), 6000);
      expect(t.outstandingOf('cara'), 10000);
      expect(t.outstandingOf('nobody'), 0);
      expect(t.apartmentOutstanding, 26000);
      expect(t.apartmentPaidCapped, 34000);
      expect(t.apartmentPaidCapped + t.apartmentOutstanding, t.total);
    });

    test('older databases without per-share totals give empty maps', () {
      final e = Expense.fromJson(expense('1', [
        {'id': 's1', 'user_id': 'ada', 'amount': '300.00', 'percentage': null},
      ]));
      final t = ExpenseTotals.compute([e], 'ada')['USD']!;
      expect(t.memberShare, isEmpty);
      expect(t.apartmentOutstanding, 0);
    });
  });

  group('update categories', () {
    test('visitor and event round-trip; unknown falls back', () {
      for (final c in UpdateCategory.values) {
        expect(UpdateCategory.fromString(c.name), c);
      }
      expect(UpdateCategory.fromString('visitor').displayName, 'Visitors');
      expect(UpdateCategory.fromString('event').displayName, 'Event');
      expect(UpdateCategory.fromString('nope'), UpdateCategory.general);
    });

    test('scheduled time keeps the exact moment', () {
      final u = ApartmentUpdate.fromJson({
        'id': 'u1',
        'apartment_id': 'a1',
        'created_by': 'ada',
        'title': 'Plumber',
        'description': 'Kitchen sink',
        'category': 'maintenance',
        'scheduled_at': '2026-12-06T14:30:00+00:00',
        'created_at': '2026-12-05T10:00:00Z',
      });
      expect(u.scheduledAt!.toUtc(), DateTime.utc(2026, 12, 6, 14, 30));
    });
  });
}
