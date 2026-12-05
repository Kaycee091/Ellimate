import 'package:flutter/material.dart';

import 'currency.dart';

/// Exact money handling. Amounts are kept as whole minor units (kobo,
/// cents, fils; whole yen) in an [int], never as floating point. Each
/// currency has its own number of decimals (ISO 4217).
class Money {
  Money._();

  /// Common currencies (the picker offers every ISO 4217 currency).
  static List<String> get currencies => Currency.commonCodes;

  static String symbol(String currency) => Currency.of(currency).symbol;

  static int decimals(String currency) => Currency.decimalsOf(currency);

  static int _scale(int decimals) {
    var v = 1;
    for (var i = 0; i < decimals; i++) {
      v *= 10;
    }
    return v;
  }

  /// Parses "1234.5", "1,234.50" or a JSON number into minor units of
  /// [currency]. Returns null for anything that is not a valid amount, or
  /// has more decimals than the currency allows.
  static int? parse(Object? value, [String currency = 'NGN']) {
    if (value == null) return null;
    final d = decimals(currency);
    final scale = _scale(d);
    if (value is int) return value * scale;
    var s = value.toString();
    s = s.replaceAll(',', '').replaceAll(' ', '').trim();
    if (s.startsWith('-')) return null;
    final m =
        RegExp(d == 0 ? r'^(\d+)(?:\.0*)?$' : '^(\\d+)(?:\\.(\\d{0,$d})0*)?\$')
            .firstMatch(s);
    if (m == null) return null;
    final whole = int.parse(m.group(1)!);
    if (d == 0) return whole;
    final frac = (m.group(2) ?? '').padRight(d, '0');
    return whole * scale + int.parse(frac);
  }

  /// Minor units -> "1234.50" (for the database).
  static String toDecimal(int minor, [String currency = 'NGN']) {
    final d = decimals(currency);
    if (d == 0) return '$minor';
    final scale = _scale(d);
    final whole = minor ~/ scale;
    final frac = (minor % scale).toString().padLeft(d, '0');
    return '$whole.$frac';
  }

  /// Minor units -> "₦1,234.50", "¥1,235", "KD 1.500".
  static String format(int minor, String currency) {
    final d = decimals(currency);
    final scale = _scale(d);
    final negative = minor < 0;
    final abs = minor.abs();
    final whole = (abs ~/ scale).toString();
    final buf = StringBuffer();
    for (var i = 0; i < whole.length; i++) {
      if (i > 0 && (whole.length - i) % 3 == 0) buf.write(',');
      buf.write(whole[i]);
    }
    final sym = symbol(currency);
    // "KSh 100", "CHF 5" but "₦100", "$5"
    final spaced = RegExp(r'[A-Za-z.]$').hasMatch(sym) ? '$sym ' : sym;
    final frac = d == 0 ? '' : '.${(abs % scale).toString().padLeft(d, '0')}';
    return '${negative ? '-' : ''}$spaced$buf$frac';
  }

  /// Splits [totalMinor] into [count] whole-cent parts that add up exactly;
  /// the first parts get the leftover cents (same rule as the database).
  static List<int> splitEqual(int totalMinor, int count) {
    if (count <= 0) return const [];
    final base = totalMinor ~/ count;
    final rest = totalMinor % count;
    return [for (var i = 0; i < count; i++) base + (i < rest ? 1 : 0)];
  }

  /// Percentages (thousandths of a percent, e.g. 33.333% = 33333) to exact
  /// amounts: rounded down, leftover cents to the largest remainders.
  static List<int> splitByPercent(int totalMinor, List<int> milliPercents) {
    final bases = <int>[];
    final fracs = <int>[];
    for (final p in milliPercents) {
      final scaled = totalMinor * p; // total * percent * 1000
      bases.add(scaled ~/ 100000);
      fracs.add(scaled % 100000);
    }
    var leftover = totalMinor - bases.fold<int>(0, (a, b) => a + b);
    final order = List.generate(milliPercents.length, (i) => i)
      ..sort((a, b) {
        final c = fracs[b].compareTo(fracs[a]);
        return c != 0 ? c : a.compareTo(b);
      });
    final out = [...bases];
    for (final i in order) {
      if (leftover <= 0) break;
      out[i] += 1;
      leftover--;
    }
    return out;
  }

  /// "33.333" -> 33333 (thousandths of a percent); null if invalid.
  static int? parsePercent(String text) {
    final s = text.replaceAll('%', '').trim();
    final m = RegExp(r'^(\d{1,3})(?:\.(\d{0,3}))?$').firstMatch(s);
    if (m == null) return null;
    final v = int.parse(m.group(1)!) * 1000 +
        int.parse((m.group(2) ?? '').padRight(3, '0'));
    return v > 100000 ? null : v;
  }

  static String percentToDecimal(int milli) {
    final whole = milli ~/ 1000;
    final frac = (milli % 1000).toString().padLeft(3, '0');
    return '$whole.$frac';
  }
}

enum ExpenseCategory {
  electricity('electricity', 'Electricity', Icons.bolt_rounded),
  water('water', 'Water', Icons.water_drop_rounded),
  internet('internet', 'Internet', Icons.wifi_rounded),
  wasteDisposal(
      'waste_disposal', 'Waste disposal', Icons.delete_outline_rounded),
  cleaningSupplies('cleaning_supplies', 'Cleaning supplies',
      Icons.cleaning_services_rounded),
  security('security', 'Security', Icons.shield_outlined),
  repairs('repairs', 'Repairs', Icons.build_rounded),
  sharedGroceries(
      'shared_groceries', 'Shared groceries', Icons.shopping_basket_rounded),
  other('other', 'Other', Icons.receipt_long_rounded);

  const ExpenseCategory(this.value, this.displayName, this.icon);
  final String value;
  final String displayName;
  final IconData icon;

  static ExpenseCategory fromValue(String? v) => values
      .firstWhere((c) => c.value == v, orElse: () => ExpenseCategory.other);
}

enum SplitMethod {
  equal('equal', 'Equally'),
  custom('custom', 'Custom amounts'),
  percentage('percentage', 'Percentages');

  const SplitMethod(this.value, this.displayName);
  final String value;
  final String displayName;

  static SplitMethod fromValue(String? v) =>
      values.firstWhere((m) => m.value == v, orElse: () => SplitMethod.equal);
}

enum PaymentStatus {
  pending('pending', 'Awaiting verification'),
  verified('verified', 'Verified'),
  rejected('rejected', 'Not confirmed');

  const PaymentStatus(this.value, this.displayName);
  final String value;
  final String displayName;

  static PaymentStatus fromValue(String? v) => values
      .firstWhere((s) => s.value == v, orElse: () => PaymentStatus.pending);
}

class ExpenseShare {
  const ExpenseShare({
    required this.id,
    this.userId,
    required this.amountMinor,
    this.percentMilli,
    this.paidMinor,
    this.pendingMinor,
  });

  final String id;

  /// Null if the person's account was deleted (the record stays).
  final String? userId;
  final int amountMinor;
  final int? percentMilli;

  /// Verified / awaiting-verification totals kept by the database (visible
  /// to every member). Null on databases before migration 009.
  final int? paidMinor;
  final int? pendingMinor;

  factory ExpenseShare.fromJson(Map<String, dynamic> json,
          [String currency = 'NGN']) =>
      ExpenseShare(
        id: json['id'] as String,
        userId: json['user_id'] as String?,
        amountMinor: Money.parse(json['amount'], currency) ?? 0,
        percentMilli: json['percentage'] == null
            ? null
            : Money.parsePercent(json['percentage'].toString()),
        paidMinor: Money.parse(json['paid_amount'], currency),
        pendingMinor: Money.parse(json['pending_amount'], currency),
      );
}

class ExpensePayment {
  const ExpensePayment({
    required this.id,
    required this.expenseId,
    this.userId,
    required this.amountMinor,
    this.note,
    this.proofPath,
    required this.status,
    required this.submittedAt,
    this.reviewedBy,
    this.reviewedAt,
    this.reviewNote,
  });

  final String id;
  final String expenseId;
  final String? userId;
  final int amountMinor;
  final String? note;
  final String? proofPath;
  final PaymentStatus status;
  final DateTime submittedAt;
  final String? reviewedBy;
  final DateTime? reviewedAt;
  final String? reviewNote;

  factory ExpensePayment.fromJson(Map<String, dynamic> json,
          [String currency = 'NGN']) =>
      ExpensePayment(
        id: json['id'] as String,
        expenseId: json['expense_id'] as String,
        userId: json['user_id'] as String?,
        amountMinor: Money.parse(json['amount'], currency) ?? 0,
        note: json['note'] as String?,
        proofPath: json['proof_path'] as String?,
        status: PaymentStatus.fromValue(json['status'] as String?),
        submittedAt: DateTime.parse(json['submitted_at'] as String),
        reviewedBy: json['reviewed_by'] as String?,
        reviewedAt: json['reviewed_at'] == null
            ? null
            : DateTime.parse(json['reviewed_at'] as String),
        reviewNote: json['review_note'] as String?,
      );
}

class Expense {
  const Expense({
    required this.id,
    required this.apartmentId,
    required this.title,
    this.description,
    required this.category,
    required this.totalMinor,
    required this.currency,
    required this.splitMethod,
    this.dueDate,
    this.receiptPath,
    this.createdBy,
    required this.createdAt,
    required this.updatedAt,
    this.shares = const [],
    this.payments = const [],
  });

  final String id;
  final String apartmentId;
  final String title;
  final String? description;
  final ExpenseCategory category;
  final int totalMinor;
  final String currency;
  final SplitMethod splitMethod;
  final DateTime? dueDate;
  final String? receiptPath;
  final String? createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<ExpenseShare> shares;

  /// Only the records the viewer may see: their own, or all for admins.
  final List<ExpensePayment> payments;

  ExpenseShare? shareOf(String? userId) {
    if (userId == null) return null;
    for (final s in shares) {
      if (s.userId == userId) return s;
    }
    return null;
  }

  int _sum(Iterable<ExpensePayment> list) =>
      list.fold(0, (a, p) => a + p.amountMinor);

  /// Verified payments only: a confirmation counts once an admin checks it.
  /// Uses the database's per-share totals (visible to every member) and
  /// falls back to the payment records the viewer can see.
  int paidBy(String? userId) =>
      shareOf(userId)?.paidMinor ??
      _sum(payments.where(
          (p) => p.userId == userId && p.status == PaymentStatus.verified));

  int pendingBy(String? userId) =>
      shareOf(userId)?.pendingMinor ??
      _sum(payments.where(
          (p) => p.userId == userId && p.status == PaymentStatus.pending));

  int owedBy(String? userId) => shareOf(userId)?.amountMinor ?? 0;

  int outstandingFor(String? userId) {
    final left = owedBy(userId) - paidBy(userId);
    return left < 0 ? 0 : left;
  }

  /// What [userId] may still confirm (not yet verified or awaiting check).
  int confirmableBy(String? userId) {
    final left = owedBy(userId) - paidBy(userId) - pendingBy(userId);
    return left < 0 ? 0 : left;
  }

  int get totalVerified => shares.every((s) => s.paidMinor != null)
      ? shares.fold(0, (a, s) => a + (s.paidMinor ?? 0))
      : _sum(payments.where((p) => p.status == PaymentStatus.verified));

  /// People with a share, in three groups for the overview.
  List<ExpenseShare> get sharesPaid => [
        for (final s in shares)
          if (s.amountMinor > 0 && outstandingFor(s.userId) == 0) s
      ];
  List<ExpenseShare> get sharesUnpaid => [
        for (final s in shares)
          if (s.amountMinor > 0 && outstandingFor(s.userId) > 0) s
      ];

  int get pendingCount =>
      payments.where((p) => p.status == PaymentStatus.pending).length;

  bool get hasActivePayments =>
      payments.any((p) => p.status != PaymentStatus.rejected);

  bool isSettledFor(String? userId) =>
      owedBy(userId) > 0 && outstandingFor(userId) == 0;

  bool isOverdue([DateTime? now]) {
    final d = dueDate;
    if (d == null) return false;
    final n = now ?? DateTime.now();
    return DateTime(n.year, n.month, n.day).isAfter(d);
  }

  factory Expense.fromJson(Map<String, dynamic> json) {
    final due = json['due_date'] as String?;
    DateTime? dueDate;
    if (due != null) {
      final d = DateTime.parse(due);
      dueDate = DateTime(d.year, d.month, d.day);
    }
    final currency = (json['currency'] as String?) ?? 'NGN';
    return Expense(
      id: json['id'] as String,
      apartmentId: json['apartment_id'] as String,
      title: json['title'] as String,
      description: json['description'] as String?,
      category: ExpenseCategory.fromValue(json['category'] as String?),
      totalMinor: Money.parse(json['total_amount'], currency) ?? 0,
      currency: currency,
      splitMethod: SplitMethod.fromValue(json['split_method'] as String?),
      dueDate: dueDate,
      receiptPath: json['receipt_path'] as String?,
      createdBy: json['created_by'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
      shares: [
        for (final s in (json['expense_shares'] as List? ?? const []))
          ExpenseShare.fromJson(Map<String, dynamic>.from(s as Map), currency),
      ],
      payments: [
        for (final p in (json['expense_payments'] as List? ?? const []))
          ExpensePayment.fromJson(
              Map<String, dynamic>.from(p as Map), currency),
      ]..sort((a, b) => b.submittedAt.compareTo(a.submittedAt)),
    );
  }
}

/// Totals for the financial dashboard, per currency.
class ExpenseTotals {
  ExpenseTotals(this.currency);
  final String currency;
  int total = 0; // everything the apartment spent
  int myShare = 0;
  int myPaid = 0; // verified
  int myPending = 0; // awaiting verification
  int get myOutstanding => (myShare - myPaid) < 0 ? 0 : myShare - myPaid;
  int apartmentPaid = 0; // verified, as visible to the viewer

  /// Everyone's shares in this currency (from the database's per-share
  /// totals, which every member may see). Empty on databases before 009.
  final Map<String?, int> memberShare = {};
  final Map<String?, int> memberPaid = {};
  final Map<String?, int> memberPending = {};

  /// Verified payments counted up to each share, so paid + outstanding
  /// always equals the shares even if a share was lowered after payment.
  int get apartmentPaidCapped => memberPaid.values.fold(0, (a, b) => a + b);

  int get apartmentOutstanding {
    var out = 0;
    memberShare.forEach((u, s) {
      final left = s - (memberPaid[u] ?? 0);
      if (left > 0) out += left;
    });
    return out;
  }

  int outstandingOf(String? userId) {
    final left = (memberShare[userId] ?? 0) - (memberPaid[userId] ?? 0);
    return left < 0 ? 0 : left;
  }

  static Map<String, ExpenseTotals> compute(
      List<Expense> expenses, String? userId) {
    final out = <String, ExpenseTotals>{};
    for (final e in expenses) {
      final t = out.putIfAbsent(e.currency, () => ExpenseTotals(e.currency));
      t.total += e.totalMinor;
      t.myShare += e.owedBy(userId);
      t.myPaid += e.paidBy(userId);
      t.myPending += e.pendingBy(userId);
      t.apartmentPaid += e.totalVerified;
      for (final s in e.shares) {
        if (s.paidMinor == null || s.amountMinor <= 0) continue;
        t.memberShare[s.userId] =
            (t.memberShare[s.userId] ?? 0) + s.amountMinor;
        t.memberPaid[s.userId] = (t.memberPaid[s.userId] ?? 0) +
            (s.paidMinor! > s.amountMinor ? s.amountMinor : s.paidMinor!);
        t.memberPending[s.userId] =
            (t.memberPending[s.userId] ?? 0) + (s.pendingMinor ?? 0);
      }
    }
    return out;
  }
}
