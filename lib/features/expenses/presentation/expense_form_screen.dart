import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/models/expense.dart';
import '../../../shared/widgets/currency_picker.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../../../shared/widgets/ellimate_text_field.dart';
import '../../roommates/presentation/roommates_screen.dart';
import '../data/expenses_repository.dart';
import 'expenses_screen.dart';
import '../../../core/security/app_lock_controller.dart';
import '../../../shared/models/member_permissions.dart';

/// Create an expense, or edit [expense] when given. Admins only.
class ExpenseFormScreen extends ConsumerStatefulWidget {
  const ExpenseFormScreen({super.key, this.expense});
  final Expense? expense;

  @override
  ConsumerState<ExpenseFormScreen> createState() => _ExpenseFormScreenState();
}

class _ExpenseFormScreenState extends ConsumerState<ExpenseFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _description;
  late final TextEditingController _total;
  late ExpenseCategory _category;
  late String _currency;
  late SplitMethod _split;
  DateTime? _dueDate;
  String? _receiptPath;
  PlatformFile? _newReceipt;

  /// Selected people, in the order shown.
  final Set<String> _selected = {};
  final Map<String, TextEditingController> _amounts = {};
  final Map<String, TextEditingController> _percents = {};
  bool _initMembers = false;
  bool _saving = false;
  String? _error;

  Expense? get _editing => widget.expense;

  /// After payments, the amount and split are fixed (the server enforces it).
  bool get _locked => _editing?.hasActivePayments ?? false;

  @override
  void initState() {
    super.initState();
    final e = _editing;
    _title = TextEditingController(text: e?.title ?? '');
    _description = TextEditingController(text: e?.description ?? '');
    _total = TextEditingController(
        text: e == null ? '' : Money.toDecimal(e.totalMinor, e.currency));
    _category = e?.category ?? ExpenseCategory.electricity;
    _currency = e?.currency ?? 'NGN';
    _split = e?.splitMethod ?? SplitMethod.equal;
    _dueDate = e?.dueDate;
    _receiptPath = e?.receiptPath;
    if (e != null) {
      for (final s in e.shares) {
        final id = s.userId;
        if (id == null) continue;
        _selected.add(id);
        _amounts[id] = TextEditingController(
            text: Money.toDecimal(s.amountMinor, e.currency));
        _percents[id] = TextEditingController(
            text: s.percentMilli == null
                ? ''
                : Money.percentToDecimal(s.percentMilli!)
                    .replaceFirst(RegExp(r'\.?0+$'), ''));
      }
      _initMembers = true;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _total.dispose();
    for (final c in [..._amounts.values, ..._percents.values]) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _amountCtl(String id) =>
      _amounts.putIfAbsent(id, () => TextEditingController());
  TextEditingController _percentCtl(String id) =>
      _percents.putIfAbsent(id, () => TextEditingController());

  /// Selected ids in the database's order (equal split hands leftover
  /// cents to the first ids).
  List<String> get _orderedSelected => _selected.toList()..sort();

  int? get _totalMinor => Money.parse(_total.text, _currency);

  /// Preview of each person's amount, or null when the split is incomplete.
  Map<String, int>? _preview() {
    final total = _totalMinor;
    final ids = _orderedSelected;
    if (total == null || total <= 0 || ids.isEmpty) return null;
    switch (_split) {
      case SplitMethod.equal:
        final parts = Money.splitEqual(total, ids.length);
        return {for (var i = 0; i < ids.length; i++) ids[i]: parts[i]};
      case SplitMethod.custom:
        final out = <String, int>{};
        for (final id in ids) {
          final v = Money.parse(_amountCtl(id).text, _currency);
          if (v == null) return null;
          out[id] = v;
        }
        return out;
      case SplitMethod.percentage:
        final ps = <int>[];
        for (final id in ids) {
          final p = Money.parsePercent(_percentCtl(id).text);
          if (p == null || p == 0) return null;
          ps.add(p);
        }
        final parts = Money.splitByPercent(total, ps);
        return {for (var i = 0; i < ids.length; i++) ids[i]: parts[i]};
    }
  }

  /// A message when the split does not add up, else null.
  String? _splitProblem() {
    final total = _totalMinor;
    if (_selected.isEmpty) return 'Choose who shares this expense.';
    if (total == null || total <= 0) return null;
    if (_split == SplitMethod.custom) {
      var sum = 0;
      for (final id in _selected) {
        final v = Money.parse(_amountCtl(id).text, _currency);
        if (v == null) return 'Enter an amount for everyone selected.';
        sum += v;
      }
      if (sum != total) {
        return 'Amounts add up to ${Money.format(sum, _currency)}, '
            'not ${Money.format(total, _currency)}.';
      }
    }
    if (_split == SplitMethod.percentage) {
      var sum = 0;
      for (final id in _selected) {
        final p = Money.parsePercent(_percentCtl(id).text);
        if (p == null || p == 0) {
          return 'Enter a percentage for everyone selected.';
        }
        sum += p;
      }
      if (sum != 100000) {
        return 'Percentages add up to ${Money.percentToDecimal(sum).replaceFirst(RegExp(r'\.?0+$'), '')}%, not 100%.';
      }
    }
    return null;
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final initial = _dueDate ?? today;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: initial.isBefore(today)
          ? initial
          : today.subtract(const Duration(days: 365)),
      lastDate: today.add(const Duration(days: 730)),
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: const ColorScheme.light(primary: AppColors.primaryCoral),
        ),
        child: child!,
      ),
    );
    if (picked != null) setState(() => _dueDate = picked);
  }

  Future<void> _pickReceipt() async {
    final r = await AppLockController.whileSuspended(
        () => FilePicker.platform.pickFiles(withData: true));
    if (r != null && r.files.isNotEmpty) {
      setState(() => _newReceipt = r.files.first);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate() || _saving) return;
    final problem = _splitProblem();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final repo = ref.read(expensesRepositoryProvider);
      final apartmentId = _editing?.apartmentId ??
          (await ref.read(currentApartmentProvider.future))?.id;
      final me = ref.read(currentUserIdProvider);
      if (apartmentId == null || me == null) {
        throw const AppException(message: 'Join an apartment first.');
      }
      var receipt = _receiptPath;
      final file = _newReceipt;
      if (file != null) {
        if (file.bytes == null) {
          throw const ValidationException(message: 'Unable to read that file.');
        }
        receipt = await repo.uploadFile(
          apartmentId: apartmentId,
          userId: me,
          bytes: file.bytes!,
          filename: file.name,
        );
      }
      final id = await repo.saveExpense(
        expenseId: _editing?.id,
        apartmentId: apartmentId,
        title: _title.text,
        description: _description.text,
        category: _category,
        totalMinor: _totalMinor!,
        currency: _currency,
        splitMethod: _split,
        dueDate: _dueDate,
        receiptPath: receipt,
        shares: [
          for (final uid in _orderedSelected)
            ShareInput(
              userId: uid,
              amountMinor: Money.parse(_amountCtl(uid).text, _currency),
              percentMilli: Money.parsePercent(_percentCtl(uid).text),
            ),
        ],
      );
      ref.invalidate(expensesProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(_editing == null ? 'Expense added.' : 'Expense updated.')));
      if (_editing == null) {
        context.pushReplacement('/expenses/$id');
      } else {
        context.pop();
      }
    } on AppException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // New: admins or allowed members. Edit: admins, or the member who
    // created it while members may create expenses.
    final isAdmin = widget.expense == null
        ? ref.watch(canDoProvider(MemberPermission.createExpenses))
        : ref.canChange(MemberPermission.createExpenses, widget.expense!.createdBy);
    final members =
        ref.watch(roommatesProvider).valueOrNull ?? const <ApartmentMember>[];
    final me = ref.watch(currentUserIdProvider);
    if (!_initMembers && members.isNotEmpty) {
      // New expenses are shared by everyone unless changed.
      _selected.addAll(members.map((m) => m.userId));
      _initMembers = true;
    }
    final preview = _preview();
    final problem = _splitProblem();

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Close',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text(_editing == null ? 'New Expense' : 'Edit Expense',
            style: AppTypography.sectionHeading),
      ),
      body: !isAdmin
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text('Only admins, or members an admin has allowed, can add expenses. Members can edit only their own.',
                    style: AppTypography.body, textAlign: TextAlign.center),
              ),
            )
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  ElliMateTextField(
                    label: 'Expense name',
                    hint: 'e.g. Electricity bill (November)',
                    controller: _title,
                    textCapitalization: TextCapitalization.sentences,
                    validator: (v) {
                      final t = v?.trim() ?? '';
                      if (t.isEmpty) return 'Name is required';
                      if (t.length > 120) return 'Keep it under 120 characters';
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),
                  ElliMateTextField(
                    label: 'Description (optional)',
                    hint: 'Meter number, period, anything useful',
                    controller: _description,
                    maxLines: 3,
                    textInputAction: TextInputAction.newline,
                    textCapitalization: TextCapitalization.sentences,
                    validator: (v) => (v?.length ?? 0) > 1000
                        ? 'Keep it under 1000 characters'
                        : null,
                  ),
                  const SizedBox(height: 14),
                  Text('Category', style: AppTypography.labelText),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final c in ExpenseCategory.values)
                      ChoiceChip(
                        avatar: Icon(c.icon, size: 16),
                        label: Text(c.displayName),
                        selected: _category == c,
                        selectedColor: AppColors.lightCoral,
                        onSelected: (_) => setState(() => _category = c),
                      ),
                  ]),
                  const SizedBox(height: 16),
                  if (_locked)
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.warning.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'Payments have been confirmed for this expense, so its amount, currency and split are locked. You can still change the other details.',
                        style: AppTypography.small,
                      ),
                    ),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      flex: 3,
                      child: TextFormField(
                        controller: _total,
                        enabled: !_locked,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                        ],
                        decoration: InputDecoration(
                          labelText: 'Total amount',
                          prefixText: Money.symbol(_currency),
                        ),
                        onChanged: (_) => setState(() {}),
                        validator: (v) {
                          final m = Money.parse(v, _currency);
                          if (m == null || m <= 0) {
                            final d = Money.decimals(_currency);
                            return d == 0
                                ? 'Enter a whole amount (no decimals in $_currency)'
                                : 'Enter an amount with at most $d decimals';
                          }
                          if (m > 99999999999999) {
                            return 'That amount is too large';
                          }
                          return null;
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: CurrencyField(
                        value: _currency,
                        enabled: !_locked,
                        onChanged: (v) => setState(() => _currency = v),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pickDate,
                        icon: const Icon(Icons.event_rounded, size: 18),
                        label: Text(_dueDate == null
                            ? 'Payment due date (optional)'
                            : 'Due ${DateFormat('EEE d MMM yyyy').format(_dueDate!)}'),
                      ),
                    ),
                    if (_dueDate != null)
                      IconButton(
                        tooltip: 'Remove due date',
                        onPressed: () => setState(() => _dueDate = null),
                        icon: const Icon(Icons.close_rounded),
                      ),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pickReceipt,
                        icon: const Icon(Icons.receipt_long_outlined, size: 18),
                        label: Text(
                          _newReceipt != null
                              ? 'Receipt: ${_newReceipt!.name}'
                              : _receiptPath != null
                                  ? 'Replace receipt'
                                  : 'Upload receipt (optional)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    if (_newReceipt != null || _receiptPath != null)
                      IconButton(
                        tooltip: 'Remove receipt',
                        onPressed: () => setState(() {
                          _newReceipt = null;
                          _receiptPath = null;
                        }),
                        icon: const Icon(Icons.close_rounded),
                      ),
                  ]),
                  const SizedBox(height: 20),
                  Text('Split', style: AppTypography.labelText),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    for (final m in SplitMethod.values)
                      ChoiceChip(
                        label: Text(m.displayName),
                        selected: _split == m,
                        selectedColor: AppColors.lightCoral,
                        onSelected:
                            _locked ? null : (_) => setState(() => _split = m),
                      ),
                  ]),
                  const SizedBox(height: 12),
                  Text('Who shares it', style: AppTypography.labelText),
                  const SizedBox(height: 4),
                  for (final m in members)
                    _MemberRow(
                      member: m,
                      isMe: m.userId == me,
                      selected: _selected.contains(m.userId),
                      enabled: !_locked,
                      split: _split,
                      amount: _amountCtl(m.userId),
                      percent: _percentCtl(m.userId),
                      preview: preview?[m.userId],
                      currency: _currency,
                      onSelected: (v) => setState(() {
                        v
                            ? _selected.add(m.userId)
                            : _selected.remove(m.userId);
                      }),
                      onChanged: () => setState(() {}),
                    ),
                  if (problem != null && (_totalMinor ?? 0) > 0) ...[
                    const SizedBox(height: 6),
                    Text(problem,
                        style: AppTypography.small
                            .copyWith(color: AppColors.error)),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.error.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(_error!,
                          style: AppTypography.small
                              .copyWith(color: AppColors.error)),
                    ),
                  ],
                  const SizedBox(height: 24),
                  ElliMateButton(
                    label: _editing == null ? 'Add Expense' : 'Save Expense',
                    onPressed: _save,
                    isLoading: _saving,
                    icon: Icons.check_rounded,
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
    );
  }
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({
    required this.member,
    required this.isMe,
    required this.selected,
    required this.enabled,
    required this.split,
    required this.amount,
    required this.percent,
    required this.preview,
    required this.currency,
    required this.onSelected,
    required this.onChanged,
  });
  final ApartmentMember member;
  final bool isMe;
  final bool selected;
  final bool enabled;
  final SplitMethod split;
  final TextEditingController amount;
  final TextEditingController percent;
  final int? preview;
  final String currency;
  final ValueChanged<bool> onSelected;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final name = member.profile?.name ?? 'Roommate';
    Widget trailing = const SizedBox.shrink();
    if (selected) {
      if (split == SplitMethod.custom) {
        trailing = SizedBox(
          width: 120,
          child: TextField(
            controller: amount,
            enabled: enabled,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))
            ],
            decoration: InputDecoration(
              isDense: true,
              hintText: '0.00',
              prefixText: Money.symbol(currency),
            ),
            onChanged: (_) => onChanged(),
          ),
        );
      } else if (split == SplitMethod.percentage) {
        trailing = Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: 70,
            child: TextField(
              controller: percent,
              enabled: enabled,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
              ],
              decoration: const InputDecoration(
                  isDense: true, hintText: '0', suffixText: '%'),
              onChanged: (_) => onChanged(),
            ),
          ),
          if (preview != null) ...[
            const SizedBox(width: 8),
            Text(Money.format(preview!, currency), style: AppTypography.small),
          ],
        ]);
      } else if (preview != null) {
        trailing = Text(Money.format(preview!, currency),
            style: AppTypography.bodyMedium);
      }
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Checkbox(
          value: selected,
          activeColor: AppColors.primaryCoral,
          onChanged: enabled ? (v) => onSelected(v ?? false) : null,
        ),
        ElliMateAvatar(
          imageUrl: member.profile?.avatarUrl,
          name: name,
          radius: 14,
          fontSize: 11,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(isMe ? '$name (you)' : name,
              style: AppTypography.body, overflow: TextOverflow.ellipsis),
        ),
        trailing,
      ]),
    );
  }
}
