import 'package:ellimate/core/services/pending_invite.dart';
import 'package:ellimate/shared/models/currency.dart';
import 'package:ellimate/shared/models/expense.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Currency list', () {
    test('has every common currency, unique codes, valid decimals', () {
      final codes = Currency.all.map((c) => c.code).toList();
      expect(codes.toSet().length, codes.length);
      expect(codes.length, greaterThan(150));
      for (final c in Currency.commonCodes) {
        expect(Currency.isKnown(c), isTrue, reason: c);
      }
      for (final c in Currency.all) {
        expect(c.code, matches(RegExp(r'^[A-Z]{3}$')));
        expect(c.decimals, inInclusiveRange(0, 3));
      }
      // sorted A-Z
      expect([...codes]..sort(), codes);
    });

    test('decimals follow ISO 4217', () {
      expect(Currency.decimalsOf('NGN'), 2);
      expect(Currency.decimalsOf('JPY'), 0);
      expect(Currency.decimalsOf('XAF'), 0);
      expect(Currency.decimalsOf('KWD'), 3);
      expect(Currency.decimalsOf('BHD'), 3);
    });

    test('search matches code, name and country', () {
      final nigeria = Currency.of('NGN');
      expect(nigeria.matches('ngn'), isTrue);
      expect(nigeria.matches('naira'), isTrue);
      expect(nigeria.matches('Nigeria'), isTrue);
      expect(nigeria.matches('yen'), isFalse);
      expect(Currency.of('EUR').matches('germany'), isTrue);
      expect(Currency.of('NGN').flag, '🇳🇬');
    });

    test('unknown code is kept with two decimals', () {
      final c = Currency.of('ZZZ');
      expect(c.code, 'ZZZ');
      expect(c.decimals, 2);
      expect(Currency.isKnown('ZZZ'), isFalse);
    });
  });

  group('Money per currency', () {
    test('zero-decimal currencies', () {
      expect(Money.parse('1500', 'JPY'), 1500);
      expect(Money.parse('1,500', 'JPY'), 1500);
      expect(Money.parse('1500.00', 'JPY'), 1500);
      expect(Money.parse('1500.5', 'JPY'), isNull);
      expect(Money.toDecimal(1500, 'JPY'), '1500');
      expect(Money.format(1234567, 'JPY'), '¥1,234,567');
    });

    test('three-decimal currencies', () {
      expect(Money.parse('1.5', 'KWD'), 1500);
      expect(Money.parse('1.234', 'KWD'), 1234);
      expect(Money.parse('1.2345', 'KWD'), isNull);
      expect(Money.toDecimal(1005, 'KWD'), '1.005');
      expect(Money.format(1500, 'KWD'), 'KD 1.500');
    });

    test('two-decimal formatting and spacing', () {
      expect(Money.format(123450, 'NGN'), '₦1,234.50');
      expect(Money.format(5, 'USD'), r'$0.05');
      expect(Money.format(10000, 'KES'), 'KSh 100.00');
      expect(Money.format(-250, 'EUR'), '-€2.50');
      expect(Money.toDecimal(5, 'USD'), '0.05');
    });

    test('parse and toDecimal round-trip', () {
      for (final code in ['NGN', 'JPY', 'KWD', 'USD']) {
        for (final minor in [0, 1, 99, 1000, 123456789]) {
          expect(Money.parse(Money.toDecimal(minor, code), code), minor,
              reason: '$code $minor');
        }
      }
    });

    test('expense parses amounts in its own currency', () {
      final e = Expense.fromJson({
        'id': 'e1',
        'apartment_id': 'a1',
        'title': 'Rice',
        'total_amount': '3000',
        'currency': 'JPY',
        'split_type': 'equal',
        'created_by': 'u1',
        'created_at': '2026-12-01T00:00:00Z',
        'updated_at': '2026-12-01T00:00:00Z',
        'expense_shares': [
          {
            'id': 's1',
            'user_id': 'u1',
            'amount': '1500',
            'paid_amount': '1500',
            'pending_amount': '0',
          },
          {
            'id': 's2',
            'user_id': 'u2',
            'amount': '1500',
            'paid_amount': '0',
            'pending_amount': '500',
          },
        ],
        'expense_payments': [],
      });
      expect(e.totalMinor, 3000);
      expect(e.paidBy('u1'), 1500);
      expect(e.pendingBy('u2'), 500);
      expect(e.totalVerified, 1500);
      expect(e.sharesPaid.map((s) => s.userId), ['u1']);
      expect(e.sharesUnpaid.map((s) => s.userId), ['u2']);
    });
  });

  group('PendingInvite.normalize', () {
    test('accepts a bare code, a link or a whole message', () {
      expect(PendingInvite.normalize(' k7qw-2m9p '), 'K7QW2M9P');
      expect(
          PendingInvite.normalize('ellimate://join?code=k7qw2m9p'), 'K7QW2M9P');
      expect(
        PendingInvite.normalize('Join "Flat" on Ellimate!\n\n'
            'Invitation code: K7QW2M9P\n\nOpen this link: ...'),
        'K7QW2M9P',
      );
    });
  });
}
