import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_exception.dart';
import '../../../shared/models/expense.dart';

/// One person's part of a split, as entered in the form.
class ShareInput {
  const ShareInput({required this.userId, this.amountMinor, this.percentMilli});
  final String userId;
  final int? amountMinor; // custom split
  final int? percentMilli; // percentage split
}

class ExpensesRepository {
  ExpensesRepository(this._supabase);

  final SupabaseClient _supabase;

  // Amounts are read as text so no precision is lost on the way.
  static const _select = 'id, apartment_id, title, description, category, '
      'total_amount::text, currency, split_method, due_date, receipt_path, '
      'created_by, created_at, updated_at, '
      'expense_shares(id, user_id, amount::text, percentage::text, '
      'paid_amount::text, pending_amount::text), '
      'expense_payments(id, expense_id, user_id, amount::text, note, proof_path, '
      'status, submitted_at, reviewed_by, reviewed_at, review_note)';

  static const maxFileBytes = 10 * 1024 * 1024;

  Never _throw(Object e, String fallback) {
    final msg =
        (e is PostgrestException ? '${e.message} ${e.code}' : e.toString())
            .toLowerCase();
    String? m;
    if (msg.contains('expense_split_mismatch')) {
      m = 'The shares must add up to the total (or 100%).';
    } else if (msg.contains('expense_invalid_amount')) {
      m = 'Enter a valid amount (no more decimal places than the currency uses).';
    } else if (msg.contains('expense_invalid_currency')) {
      m = 'Choose a valid currency.';
    } else if (msg.contains('expense_invalid_percentage')) {
      m = 'Enter valid percentages (more than 0, at most 100).';
    } else if (msg.contains('expense_no_members') ||
        msg.contains('expense_invalid_members')) {
      m = 'Choose who shares this expense.';
    } else if (msg.contains('assignee_not_member')) {
      m = 'One of those people is no longer in this apartment.';
    } else if (msg.contains('expense_has_payments')) {
      m = 'People have already paid towards this expense, so its amount and '
          'split can no longer change. You can still edit the details.';
    } else if (msg.contains('expense_overpayment')) {
      m = 'That is more than you still owe for this expense.';
    } else if (msg.contains('expense_not_your_share')) {
      m = 'You have no share in this expense.';
    } else if (msg.contains('payment_not_pending')) {
      m = 'This payment was already reviewed.';
    } else if (msg.contains('expense_not_found') ||
        msg.contains('payment_not_found')) {
      throw const NotFoundException(message: 'This expense no longer exists.');
    } else if (msg.contains('invalid_receipt')) {
      m = 'The receipt could not be attached. Upload it again.';
    } else if (msg.contains('expense_invalid_details')) {
      m = 'Check the expense details (title, category and currency).';
    } else if (msg.contains('unauthorized') ||
        msg.contains('42501') ||
        msg.contains('row-level security')) {
      throw const AppAuthException(
          message: "You don't have permission to do that. Ask an admin.");
    } else if (msg.contains('pgrst202') ||
        msg.contains('42p01') ||
        msg.contains('pgrst205') ||
        msg.contains('could not find')) {
      m = 'Expenses are not set up on the server yet. Ask the app owner to '
          'run migration 008.';
    } else if (msg.contains('failed to fetch') ||
        msg.contains('socket') ||
        msg.contains('connection')) {
      throw const NetworkException();
    }
    if (m != null) throw ValidationException(message: m);
    throw DatabaseException(message: fallback, originalError: e);
  }

  Future<List<Expense>> fetchExpenses(String apartmentId) async {
    try {
      List data;
      try {
        data = await _supabase
            .from('expenses')
            .select(_select)
            .eq('apartment_id', apartmentId)
            .order('created_at', ascending: false)
            .limit(300);
      } on PostgrestException catch (e) {
        // Before migration 009 the shares have no paid/pending columns
        if (e.code != '42703') rethrow;
        data = await _supabase
            .from('expenses')
            .select(_select.replaceAll(
                ', paid_amount::text, pending_amount::text', ''))
            .eq('apartment_id', apartmentId)
            .order('created_at', ascending: false)
            .limit(300);
      }
      return data
          .map((e) => Expense.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      _throw(e, 'Unable to load expenses.');
    }
  }

  /// The `save_expense` parameters (exact decimals as text).
  static Map<String, dynamic> saveParams({
    String? expenseId,
    required String apartmentId,
    required String title,
    String? description,
    required ExpenseCategory category,
    required int totalMinor,
    required String currency,
    required SplitMethod splitMethod,
    required List<ShareInput> shares,
    DateTime? dueDate,
    String? receiptPath,
  }) {
    final desc = (description ?? '').trim();
    return {
      'p_apartment_id': apartmentId,
      'p_expense_id': expenseId,
      'p_title': title.trim(),
      'p_description': desc.isEmpty ? null : desc,
      'p_category': category.value,
      'p_total_amount': Money.toDecimal(totalMinor, currency),
      'p_currency': currency,
      'p_split_method': splitMethod.value,
      'p_due_date': dueDate == null
          ? null
          : '${dueDate.year.toString().padLeft(4, '0')}-'
              '${dueDate.month.toString().padLeft(2, '0')}-'
              '${dueDate.day.toString().padLeft(2, '0')}',
      'p_receipt_path': receiptPath,
      'p_shares': [
        for (final s in shares)
          {
            'user_id': s.userId,
            if (splitMethod == SplitMethod.custom && s.amountMinor != null)
              'amount': Money.toDecimal(s.amountMinor!, currency),
            if (splitMethod == SplitMethod.percentage && s.percentMilli != null)
              'percentage': Money.percentToDecimal(s.percentMilli!),
          },
      ],
    };
  }

  Future<String> saveExpense({
    String? expenseId,
    required String apartmentId,
    required String title,
    String? description,
    required ExpenseCategory category,
    required int totalMinor,
    required String currency,
    required SplitMethod splitMethod,
    required List<ShareInput> shares,
    DateTime? dueDate,
    String? receiptPath,
  }) async {
    if (title.trim().isEmpty) {
      throw const ValidationException(message: 'Give the expense a name.');
    }
    if (totalMinor <= 0) {
      throw const ValidationException(message: 'Enter the total amount.');
    }
    if (shares.isEmpty) {
      throw const ValidationException(
          message: 'Choose who shares this expense.');
    }
    try {
      final id = await _supabase.rpc('save_expense',
          params: saveParams(
            expenseId: expenseId,
            apartmentId: apartmentId,
            title: title,
            description: description,
            category: category,
            totalMinor: totalMinor,
            currency: currency,
            splitMethod: splitMethod,
            shares: shares,
            dueDate: dueDate,
            receiptPath: receiptPath,
          ));
      return id as String;
    } catch (e) {
      _throw(e, 'Unable to save the expense.');
    }
  }

  Future<void> deleteExpense(String expenseId) async {
    try {
      await _supabase
          .rpc('delete_expense', params: {'p_expense_id': expenseId});
    } catch (e) {
      _throw(e, 'Unable to delete the expense.');
    }
  }

  Future<void> submitPayment({
    required String expenseId,
    required int amountMinor,
    String currency = 'NGN',
    String? note,
    String? proofPath,
  }) async {
    if (amountMinor <= 0) {
      throw const ValidationException(message: 'Enter the amount you paid.');
    }
    try {
      await _supabase.rpc('submit_expense_payment', params: {
        'p_expense_id': expenseId,
        'p_amount': Money.toDecimal(amountMinor, currency),
        'p_note': (note ?? '').trim().isEmpty ? null : note!.trim(),
        'p_proof_path': proofPath,
      });
    } catch (e) {
      _throw(e, 'Unable to send the payment confirmation.');
    }
  }

  Future<void> cancelPayment(String paymentId) async {
    try {
      await _supabase
          .rpc('cancel_expense_payment', params: {'p_payment_id': paymentId});
    } catch (e) {
      _throw(e, 'Unable to withdraw the confirmation.');
    }
  }

  Future<void> reviewPayment(String paymentId,
      {required bool approve, String? note}) async {
    try {
      await _supabase.rpc('review_expense_payment', params: {
        'p_payment_id': paymentId,
        'p_approve': approve,
        'p_note': (note ?? '').trim().isEmpty ? null : note!.trim(),
      });
    } catch (e) {
      _throw(e, 'Unable to review the payment.');
    }
  }

  /// Uploads a receipt or payment proof to the caller's private folder.
  Future<String> uploadFile({
    required String apartmentId,
    required String userId,
    required Uint8List bytes,
    required String filename,
  }) async {
    if (bytes.isEmpty) {
      throw const ValidationException(message: 'That file is empty.');
    }
    if (bytes.length > maxFileBytes) {
      throw const ValidationException(
          message: 'Receipts can be at most 10 MB.');
    }
    final safe = filename.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final path = '$apartmentId/$userId/${const Uuid().v4()}_$safe';
    try {
      await _supabase.storage
          .from(AppConstants.expenseReceiptsBucket)
          .uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: _mime(safe), upsert: false),
          );
      return path;
    } on StorageException catch (e) {
      if (e.message.toLowerCase().contains('bucket not found')) {
        throw const ValidationException(
            message: 'Receipts are not set up yet. Ask the app owner to run '
                'migration 008.');
      }
      throw DatabaseException(
          message: 'Upload failed: ${e.message}', originalError: e);
    }
  }

  Future<String> signedUrl(String path) async {
    try {
      return await _supabase.storage
          .from(AppConstants.expenseReceiptsBucket)
          .createSignedUrl(path, 3600);
    } catch (e) {
      throw DatabaseException(
          message: 'This file is not available.', originalError: e);
    }
  }

  static String _mime(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    return switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'heic' => 'image/heic',
      'pdf' => 'application/pdf',
      _ => 'application/octet-stream',
    };
  }

  RealtimeChannel subscribe({
    required String apartmentId,
    required void Function() onChange,
  }) {
    final filter = PostgresChangeFilter(
      type: PostgresChangeFilterType.eq,
      column: 'apartment_id',
      value: apartmentId,
    );
    void cb(PostgresChangePayload _) => onChange();
    return _supabase
        .channel(
            'expenses:$apartmentId:${DateTime.now().microsecondsSinceEpoch}')
        .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'expenses',
            filter: filter,
            callback: cb)
        // Shares and payments carry no apartment id; RLS limits what we get.
        .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'expense_shares',
            callback: cb)
        .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'expense_payments',
            callback: cb)
        .subscribe();
  }
}
