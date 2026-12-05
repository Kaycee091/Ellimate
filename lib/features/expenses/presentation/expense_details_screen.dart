import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/expense.dart';
import '../../../shared/widgets/ellimate_states.dart';
import 'expenses_screen.dart';
import '../../../core/security/app_lock_controller.dart';
import '../../../shared/models/member_permissions.dart';

class ExpenseDetailsScreen extends ConsumerWidget {
  const ExpenseDetailsScreen({super.key, required this.expenseId});
  final String expenseId;

  Future<void> _openFile(
      BuildContext context, WidgetRef ref, String path) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final url = await ref.read(expensesRepositoryProvider).signedUrl(path);
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } on AppException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, Expense e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete expense?'),
        content: Text(
          e.hasActivePayments
              ? '"${e.title}" and its payment records will be removed for everyone. '
                  'This cannot be undone.'
              : '"${e.title}" will be removed for everyone.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child:
                const Text('Delete', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(expensesRepositoryProvider).deleteExpense(e.id);
      ref.invalidate(expensesProvider);
      if (context.mounted) {
        context.canPop() ? context.pop() : context.go('/expenses');
      }
      messenger.showSnackBar(const SnackBar(content: Text('Expense deleted.')));
    } on AppException catch (err) {
      messenger.showSnackBar(SnackBar(content: Text(err.message)));
    }
  }

  Future<void> _confirmPayment(
      BuildContext context, WidgetRef ref, Expense e) async {
    final submitted = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _PaymentSheet(expense: e),
    );
    if (submitted == true && context.mounted) {
      ref.invalidate(expensesProvider);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Payment confirmation sent. An admin will verify it.'),
      ));
    }
  }

  Future<void> _review(BuildContext context, WidgetRef ref, ExpensePayment p,
      {required bool approve}) async {
    String? note;
    if (!approve) {
      final controller = TextEditingController();
      note = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Reject this payment?'),
          content: TextField(
            controller: controller,
            maxLength: 500,
            decoration: const InputDecoration(
                hintText: 'Reason (optional), e.g. transfer not received'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('Reject',
                  style: TextStyle(color: AppColors.error)),
            ),
          ],
        ),
      );
      controller.dispose();
      if (note == null) return;
    }
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(expensesRepositoryProvider)
          .reviewPayment(p.id, approve: approve, note: note);
      ref.invalidate(expensesProvider);
      messenger.showSnackBar(SnackBar(
          content: Text(approve ? 'Payment verified.' : 'Payment rejected.')));
    } on AppException catch (err) {
      messenger.showSnackBar(SnackBar(content: Text(err.message)));
    }
  }

  Future<void> _withdraw(
      BuildContext context, WidgetRef ref, ExpensePayment p) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(expensesRepositoryProvider).cancelPayment(p.id);
      ref.invalidate(expensesProvider);
      messenger.showSnackBar(
          const SnackBar(content: Text('Payment confirmation withdrawn.')));
    } on AppException catch (err) {
      messenger.showSnackBar(SnackBar(content: Text(err.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(expensesProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final me = ref.watch(currentUserIdProvider);
    final members = ref.watch(expenseMembersProvider);

    final expense =
        async.valueOrNull?.where((e) => e.id == expenseId).firstOrNull;

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/expenses'),
        ),
        title: Text('Expense', style: AppTypography.sectionHeading),
        actions: [
          if (expense != null &&
              ref.canChange(MemberPermission.createExpenses, expense.createdBy)) ...[
            IconButton(
              tooltip: 'Edit expense',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () =>
                  context.push('/expenses/${expense.id}/edit', extra: expense),
            ),
            IconButton(
              tooltip: 'Delete expense',
              icon: const Icon(Icons.delete_outline_rounded,
                  color: AppColors.error),
              onPressed: () => _delete(context, ref, expense),
            ),
          ],
        ],
      ),
      body: async.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: friendlyError(e),
          onRetry: () => ref.invalidate(expensesProvider),
        ),
        data: (_) {
          final e = expense;
          if (e == null) {
            return const ElliMateEmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'Expense not found',
              subtitle: 'It may have been deleted.',
            );
          }
          final c = e.currency;
          final myShare = e.shareOf(me);
          final status = myShareStatus(e, me);
          final canConfirm = e.confirmableBy(me) > 0;

          return RefreshIndicator(
            color: AppColors.primaryCoral,
            onRefresh: () async {
              ref.invalidate(expensesProvider);
              await ref.read(expensesProvider.future);
            },
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                _Card(children: [
                  Row(children: [
                    Icon(e.category.icon, color: AppColors.primaryCoral),
                    const SizedBox(width: 8),
                    Text(e.category.displayName, style: AppTypography.small),
                    const Spacer(),
                    if (e.isOverdue() && e.outstandingFor(me) > 0)
                      const StatusPill(
                          label: 'Overdue', color: AppColors.error),
                  ]),
                  const SizedBox(height: 8),
                  Text(e.title, style: AppTypography.sectionHeading),
                  const SizedBox(height: 4),
                  Text(Money.format(e.totalMinor, c),
                      style: AppTypography.screenHeading),
                  if (e.description != null) ...[
                    const SizedBox(height: 8),
                    Text(e.description!,
                        style: AppTypography.body
                            .copyWith(color: AppColors.secondaryText)),
                  ],
                  const SizedBox(height: 12),
                  _Row('Split', e.splitMethod.displayName),
                  _Row('Currency', c),
                  _Row(
                      'Payment due',
                      e.dueDate == null
                          ? 'No date set'
                          : formatDue(e.dueDate!)),
                  _Row('Added by',
                      '${memberName(members, e.createdBy, me)} · ${DateFormat('d MMM yyyy').format(e.createdAt.toLocal())}'),
                  if (e.receiptPath != null) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () => _openFile(context, ref, e.receiptPath!),
                      icon: const Icon(Icons.receipt_long_outlined, size: 18),
                      label: const Text('View receipt'),
                    ),
                  ],
                ]),
                const SizedBox(height: 12),
                if (myShare != null) ...[
                  _Card(children: [
                    Row(children: [
                      Text('Your share', style: AppTypography.bodySemiBold),
                      const Spacer(),
                      if (status != null)
                        StatusPill(label: status.label, color: status.color),
                    ]),
                    const SizedBox(height: 8),
                    _Row('Amount', Money.format(myShare.amountMinor, c)),
                    _Row('Paid (verified)', Money.format(e.paidBy(me), c)),
                    if (e.pendingBy(me) > 0)
                      _Row('Awaiting verification',
                          Money.format(e.pendingBy(me), c)),
                    _Row('Outstanding', Money.format(e.outstandingFor(me), c)),
                    if (canConfirm) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primaryCoral,
                            foregroundColor: AppColors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          onPressed: () => _confirmPayment(context, ref, e),
                          icon: const Icon(Icons.payments_outlined),
                          label: const Text('Confirm a payment'),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'ElliMate does not move money. Pay the usual way, then confirm here so an admin can verify it.',
                        style: AppTypography.caption,
                      ),
                    ],
                  ]),
                  const SizedBox(height: 12),
                ],
                _Card(children: [
                  Text('Who pays what', style: AppTypography.bodySemiBold),
                  const SizedBox(height: 8),
                  for (final s in e.shares)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(children: [
                        Expanded(
                          child: Text(
                            memberName(members, s.userId, me) +
                                (s.percentMilli != null
                                    ? ' (${Money.percentToDecimal(s.percentMilli!).replaceFirst(RegExp(r'\.?0+$'), '')}%)'
                                    : ''),
                            style: AppTypography.body,
                          ),
                        ),
                        // Paid / unpaid is visible to every member; the
                        // payment records themselves stay private.
                        if (isAdmin ||
                            s.userId == me ||
                            s.paidMinor != null) ...[
                          _ShareState(expense: e, userId: s.userId),
                          const SizedBox(width: 8),
                        ],
                        Text(Money.format(s.amountMinor, c),
                            style: AppTypography.bodyMedium),
                      ]),
                    ),
                ]),
                const SizedBox(height: 12),
                _Card(children: [
                  Text(isAdmin ? 'Payment records' : 'Your payment history',
                      style: AppTypography.bodySemiBold),
                  const SizedBox(height: 8),
                  if (e.payments.isEmpty)
                    Text('No payments confirmed yet.',
                        style: AppTypography.small)
                  else
                    for (final p in e.payments)
                      _PaymentTile(
                        payment: p,
                        currency: c,
                        who: memberName(members, p.userId, me),
                        reviewer: p.reviewedBy == null
                            ? null
                            : memberName(members, p.reviewedBy, me),
                        canReview: isAdmin && p.status == PaymentStatus.pending,
                        canWithdraw:
                            p.userId == me && p.status == PaymentStatus.pending,
                        onVerify: () => _review(context, ref, p, approve: true),
                        onReject: () =>
                            _review(context, ref, p, approve: false),
                        onWithdraw: () => _withdraw(context, ref, p),
                        onProof: p.proofPath == null
                            ? null
                            : () => _openFile(context, ref, p.proofPath!),
                      ),
                ]),
                const SizedBox(height: 40),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ShareState extends StatelessWidget {
  const _ShareState({required this.expense, required this.userId});
  final Expense expense;
  final String? userId;

  @override
  Widget build(BuildContext context) {
    final owed = expense.owedBy(userId);
    if (owed == 0) return const SizedBox.shrink();
    final paid = expense.paidBy(userId);
    if (paid >= owed) {
      return const StatusPill(label: 'Paid', color: AppColors.success);
    }
    if (expense.pendingBy(userId) > 0) {
      return const StatusPill(label: 'To verify', color: AppColors.warning);
    }
    if (paid > 0) {
      return const StatusPill(label: 'Partly paid', color: AppColors.warning);
    }
    return const StatusPill(label: 'Unpaid', color: AppColors.error);
  }
}

class _PaymentTile extends StatelessWidget {
  const _PaymentTile({
    required this.payment,
    required this.currency,
    required this.who,
    required this.reviewer,
    required this.canReview,
    required this.canWithdraw,
    required this.onVerify,
    required this.onReject,
    required this.onWithdraw,
    required this.onProof,
  });
  final ExpensePayment payment;
  final String currency;
  final String who;
  final String? reviewer;
  final bool canReview;
  final bool canWithdraw;
  final VoidCallback onVerify;
  final VoidCallback onReject;
  final VoidCallback onWithdraw;
  final VoidCallback? onProof;

  @override
  Widget build(BuildContext context) {
    final p = payment;
    final color = switch (p.status) {
      PaymentStatus.verified => AppColors.success,
      PaymentStatus.rejected => AppColors.error,
      PaymentStatus.pending => AppColors.warning,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.lightBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
              child: Text('$who · ${Money.format(p.amountMinor, currency)}',
                  style: AppTypography.bodyMedium),
            ),
            StatusPill(label: p.status.displayName, color: color),
          ]),
          const SizedBox(height: 4),
          Text(
            'Sent ${DateFormat('d MMM yyyy, h:mm a').format(p.submittedAt.toLocal())}'
            '${reviewer != null && p.reviewedAt != null ? ' · reviewed by $reviewer ${DateFormat('d MMM').format(p.reviewedAt!.toLocal())}' : ''}',
            style: AppTypography.caption,
          ),
          if (p.note != null) ...[
            const SizedBox(height: 4),
            Text('“${p.note}”', style: AppTypography.small),
          ],
          if (p.reviewNote != null) ...[
            const SizedBox(height: 4),
            Text('Admin: ${p.reviewNote}', style: AppTypography.small),
          ],
          if (onProof != null || canReview || canWithdraw)
            Wrap(spacing: 8, children: [
              if (onProof != null)
                TextButton.icon(
                  onPressed: onProof,
                  icon: const Icon(Icons.attachment_rounded, size: 18),
                  label: const Text('View proof'),
                ),
              if (canReview) ...[
                TextButton.icon(
                  onPressed: onVerify,
                  icon: const Icon(Icons.check_circle_outline,
                      size: 18, color: AppColors.success),
                  label: const Text('Verify',
                      style: TextStyle(color: AppColors.success)),
                ),
                TextButton.icon(
                  onPressed: onReject,
                  icon: const Icon(Icons.cancel_outlined,
                      size: 18, color: AppColors.error),
                  label: const Text('Reject',
                      style: TextStyle(color: AppColors.error)),
                ),
              ],
              if (canWithdraw)
                TextButton(
                    onPressed: onWithdraw, child: const Text('Withdraw')),
            ]),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.cardSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.lightBorder),
          boxShadow: AppColors.cardShadow,
        ),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(width: 150, child: Text(label, style: AppTypography.small)),
          Expanded(child: Text(value, style: AppTypography.bodyMedium)),
        ]),
      );
}

/// Amount, note and optional proof for a payment confirmation.
class _PaymentSheet extends ConsumerStatefulWidget {
  const _PaymentSheet({required this.expense});
  final Expense expense;

  @override
  ConsumerState<_PaymentSheet> createState() => _PaymentSheetState();
}

class _PaymentSheetState extends ConsumerState<_PaymentSheet> {
  late final TextEditingController _amount;
  final _note = TextEditingController();
  PlatformFile? _proof;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final me = ref.read(currentUserIdProvider);
    _amount = TextEditingController(
        text: Money.toDecimal(
            widget.expense.confirmableBy(me), widget.expense.currency));
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickProof() async {
    final r = await AppLockController.whileSuspended(
        () => FilePicker.platform.pickFiles(withData: true));
    if (r != null && r.files.isNotEmpty) setState(() => _proof = r.files.first);
  }

  Future<void> _submit() async {
    final me = ref.read(currentUserIdProvider);
    final e = widget.expense;
    final amount = Money.parse(_amount.text, e.currency);
    final max = e.confirmableBy(me);
    if (amount == null || amount <= 0) {
      setState(
          () => _error = 'Enter the amount you paid, e.g. 1500 or 1500.50.');
      return;
    }
    if (amount > max) {
      setState(() => _error =
          'That is more than you still owe (${Money.format(max, e.currency)}).');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(expensesRepositoryProvider);
      String? proofPath;
      final proof = _proof;
      if (proof != null) {
        if (proof.bytes == null) {
          throw const ValidationException(message: 'Unable to read that file.');
        }
        proofPath = await repo.uploadFile(
          apartmentId: e.apartmentId,
          userId: me!,
          bytes: proof.bytes!,
          filename: proof.name,
        );
      }
      await repo.submitPayment(
        expenseId: e.id,
        amountMinor: amount,
        currency: e.currency,
        note: _note.text,
        proofPath: proofPath,
      );
      if (mounted) Navigator.pop(context, true);
    } on AppException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.expense;
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Confirm a payment', style: AppTypography.sectionHeading),
              const SizedBox(height: 4),
              Text(e.title, style: AppTypography.small),
              const SizedBox(height: 16),
              TextField(
                controller: _amount,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                decoration: InputDecoration(
                  labelText: 'Amount paid',
                  prefixText: Money.symbol(e.currency),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _note,
                maxLength: 500,
                decoration: const InputDecoration(
                  labelText: 'Note (optional)',
                  hintText: 'e.g. bank transfer reference',
                ),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _pickProof,
                icon: const Icon(Icons.attach_file_rounded, size: 18),
                label: Text(_proof == null
                    ? 'Attach proof (optional)'
                    : 'Proof: ${_proof!.name}'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style:
                        AppTypography.small.copyWith(color: AppColors.error)),
              ],
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primaryCoral,
                    foregroundColor: AppColors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: AppColors.white))
                      : const Text('Send for verification'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
