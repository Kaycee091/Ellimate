import 'package:ellimate/features/expenses/data/expenses_repository.dart';
import 'package:ellimate/shared/models/expense.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Money', () {
    test('parses amounts exactly', () {
      expect(Money.parse('1234.5'), 123450);
      expect(Money.parse('1,234.50'), 123450);
      expect(Money.parse('0.01'), 1);
      expect(Money.parse('333.330'), 33333);
      expect(Money.parse('15000'), 1500000);
      expect(Money.parse(42), 4200);
      expect(Money.parse(0.1), 10);
      expect(Money.parse('12.345'), isNull);
      expect(Money.parse('-5'), isNull);
      expect(Money.parse('abc'), isNull);
      expect(Money.parse(null), isNull);
    });

    test('formats with symbol and separators', () {
      expect(Money.format(123456789, 'NGN'), '₦1,234,567.89');
      expect(Money.format(5, 'USD'), r'$0.05');
      expect(Money.format(100000, 'GBP'), '£1,000.00');
      expect(Money.toDecimal(33334), '333.34');
      expect(Money.toDecimal(7), '0.07');
    });

    test('equal split adds up exactly (same rule as the database)', () {
      expect(Money.splitEqual(100000, 3), [33334, 33333, 33333]);
      expect(Money.splitEqual(100, 3), [34, 33, 33]);
      expect(Money.splitEqual(1, 2), [1, 0]);
      final parts = Money.splitEqual(9999999, 7);
      expect(parts.reduce((a, b) => a + b), 9999999);
    });

    test('percentage split adds up exactly', () {
      final parts = Money.splitByPercent(10001, [50000, 30000, 20000]);
      expect(parts.reduce((a, b) => a + b), 10001);
      expect(parts, [5001, 3000, 2000]);
      final thirds = Money.splitByPercent(100000, [33333, 33333, 33334]);
      expect(thirds.reduce((a, b) => a + b), 100000);
    });

    test('percent parsing', () {
      expect(Money.parsePercent('33.333'), 33333);
      expect(Money.parsePercent('50%'), 50000);
      expect(Money.parsePercent('100'), 100000);
      expect(Money.parsePercent('100.5'), isNull);
      expect(Money.parsePercent('1.2345'), isNull);
      expect(Money.percentToDecimal(33333), '33.333');
    });
  });

  group('Expense', () {
    Map<String, dynamic> json() => {
          'id': 'e1',
          'apartment_id': 'a1',
          'title': 'Electricity',
          'category': 'electricity',
          'total_amount': '1000.00',
          'currency': 'NGN',
          'split_method': 'equal',
          'due_date': '2026-12-10',
          'created_by': 'ada',
          'created_at': '2026-12-01T10:00:00Z',
          'updated_at': '2026-12-01T10:00:00Z',
          'expense_shares': [
            {
              'id': 's1',
              'user_id': 'ada',
              'amount': '333.34',
              'percentage': null
            },
            {
              'id': 's2',
              'user_id': 'bob',
              'amount': '333.33',
              'percentage': null
            },
            {
              'id': 's3',
              'user_id': 'cara',
              'amount': '333.33',
              'percentage': null
            },
          ],
          'expense_payments': [
            {
              'id': 'p1',
              'expense_id': 'e1',
              'user_id': 'bob',
              'amount': '200.00',
              'status': 'verified',
              'submitted_at': '2026-12-02T10:00:00Z',
            },
            {
              'id': 'p2',
              'expense_id': 'e1',
              'user_id': 'bob',
              'amount': '100.00',
              'status': 'pending',
              'submitted_at': '2026-12-03T10:00:00Z',
            },
            {
              'id': 'p3',
              'expense_id': 'e1',
              'user_id': 'cara',
              'amount': '333.33',
              'status': 'rejected',
              'submitted_at': '2026-12-03T11:00:00Z',
            },
          ],
        };

    test('only verified payments count as paid', () {
      final e = Expense.fromJson(json());
      expect(e.totalMinor, 100000);
      expect(e.category, ExpenseCategory.electricity);
      expect(e.owedBy('bob'), 33333);
      expect(e.paidBy('bob'), 20000);
      expect(e.pendingBy('bob'), 10000);
      expect(e.outstandingFor('bob'), 13333);
      expect(e.confirmableBy('bob'), 3333);
      // A rejected confirmation does not count at all
      expect(e.paidBy('cara'), 0);
      expect(e.outstandingFor('cara'), 33333);
      expect(e.pendingCount, 1);
      expect(e.payments.first.id, 'p3'); // newest first
      expect(e.owedBy('dan'), 0);
    });

    test('overdue and dashboard totals', () {
      final e = Expense.fromJson(json());
      expect(e.isOverdue(DateTime(2026, 12, 10, 23)), isFalse);
      expect(e.isOverdue(DateTime(2026, 12, 11)), isTrue);
      final t = ExpenseTotals.compute([e], 'bob')['NGN']!;
      expect(t.total, 100000);
      expect(t.myShare, 33333);
      expect(t.myPaid, 20000);
      expect(t.myPending, 10000);
      expect(t.myOutstanding, 13333);
    });

    test('save parameters use exact decimal text', () {
      final p = ExpensesRepository.saveParams(
        apartmentId: 'a1',
        title: '  Internet ',
        category: ExpenseCategory.internet,
        totalMinor: 1000001,
        currency: 'NGN',
        splitMethod: SplitMethod.percentage,
        dueDate: DateTime(2026, 1, 5),
        shares: const [
          ShareInput(userId: 'a', percentMilli: 60000, amountMinor: 1),
          ShareInput(userId: 'b', percentMilli: 40000),
        ],
      );
      expect(p['p_title'], 'Internet');
      expect(p['p_total_amount'], '10000.01');
      expect(p['p_due_date'], '2026-01-05');
      expect(p['p_split_method'], 'percentage');
      expect(p['p_shares'], [
        {'user_id': 'a', 'percentage': '60.000'},
        {'user_id': 'b', 'percentage': '40.000'},
      ]);
    });
  });
}
