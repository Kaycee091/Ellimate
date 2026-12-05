import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/models/chore.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../../../shared/widgets/ellimate_text_field.dart';
import '../../roommates/presentation/roommates_screen.dart';
import 'chores_screen.dart';
import '../../../shared/widgets/digital_time_picker.dart';
import '../../../shared/models/member_permissions.dart';

/// Create a chore, or edit [chore] when given. Admins only.
class ChoreFormScreen extends ConsumerStatefulWidget {
  const ChoreFormScreen({super.key, this.chore});
  final Chore? chore;

  @override
  ConsumerState<ChoreFormScreen> createState() => _ChoreFormScreenState();
}

class _ChoreFormScreenState extends ConsumerState<ChoreFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _description;
  late ChoreCategory _category;
  late ChoreRecurrence _recurrence;
  String? _customCategoryId;
  late int _interval;
  List<String> _assignees = const []; // empty = everyone
  late DateTime _dueDate;
  TimeOfDay? _dueTime;
  bool _isSaving = false;
  String? _error;

  bool get _isEdit => widget.chore != null;

  @override
  void initState() {
    super.initState();
    final c = widget.chore;
    final now = DateTime.now();
    _title = TextEditingController(text: c?.title ?? '');
    _description = TextEditingController(text: c?.description ?? '');
    _category = c?.category ?? ChoreCategory.generalCleaning;
    _customCategoryId = c?.customCategoryId;
    _recurrence = c?.recurrence ?? ChoreRecurrence.none;
    _interval = c?.recurrenceInterval ?? 1;
    _assignees = c?.assignees ?? const [];
    _dueDate = c?.dueDate ?? DateTime(now.year, now.month, now.day);
    _dueTime = c?.dueTime;
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Theme _themed(BuildContext context, Widget? child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.light(primary: AppColors.primaryCoral),
        ),
        child: child!,
      );

  Future<void> _pickDate() async {
    final today = DateTime.now();
    final first = DateTime(today.year, today.month, today.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueDate.isBefore(first) ? first : _dueDate,
      firstDate: _dueDate.isBefore(first) ? _dueDate : first,
      lastDate: first.add(const Duration(days: 365)),
      builder: _themed,
    );
    if (picked != null) setState(() => _dueDate = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showDigitalTimePicker(
      context,
      initialTime: _dueTime ?? const TimeOfDay(hour: 18, minute: 0),
      helpText: 'Due time',
    );
    if (picked != null) setState(() => _dueTime = picked);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate() || _isSaving) return;
    setState(() {
      _isSaving = true;
      _error = null;
    });

    try {
      final repo = ref.read(choresRepositoryProvider);
      final String apartmentId;
      if (_isEdit) {
        apartmentId = widget.chore!.apartmentId;
      } else {
        final apartment = await ref.read(currentApartmentProvider.future);
        if (apartment == null) {
          throw const AppException(message: 'Join an apartment first.');
        }
        apartmentId = apartment.id;
      }
      final members = ref.read(roommatesProvider).valueOrNull;
      await repo.saveChore(
        choreId: widget.chore?.id,
        apartmentId: apartmentId,
        title: _title.text,
        description: _description.text,
        category: _category,
        customCategoryId: _customCategoryId,
        // Drop people who have left since the chore was made.
        assignees: members == null
            ? _assignees
            : _assignees
                .where((id) => members.any((m) => m.userId == id))
                .toList(),
        dueDate: _dueDate,
        dueTime: _dueTime,
        recurrence: _recurrence,
        recurrenceInterval: _interval,
      );
      ref.invalidate(choresProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_isEdit ? 'Chore updated.' : 'Chore added.'),
        ));
        context.pop();
      }
    } on AppException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _pickAssignees(List<ApartmentMember> members) async {
    final picked = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) =>
          AssigneePickerSheet(members: members, initial: _assignees),
    );
    if (picked != null && mounted) setState(() => _assignees = picked);
  }

  String _assigneeSummary(List<ApartmentMember> members) {
    final names = [
      for (final m in members)
        if (_assignees.contains(m.userId)) m.profile?.name ?? 'Roommate',
    ];
    if (names.isEmpty) return 'Everyone (any roommate)';
    return names.join(', ');
  }

  Future<void> _addCategory() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New category'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'e.g. Balcony'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final apartment = await ref.read(currentApartmentProvider.future);
      if (apartment == null) return;
      final created = await ref
          .read(choresRepositoryProvider)
          .addCategory(apartmentId: apartment.id, name: name);
      ref.invalidate(choreCategoriesProvider);
      if (mounted) {
        setState(() {
          _category = ChoreCategory.custom;
          _customCategoryId = created.id;
        });
      }
    } on AppException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _deleteCategory(ChoreCategoryOption option) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${option.name}"?'),
        content: const Text(
            'Chores in this category keep their details and show as "Custom".'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child:
                const Text('Delete', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(choresRepositoryProvider).deleteCategory(option.id);
      ref.invalidate(choreCategoriesProvider);
      ref.invalidate(choresProvider);
      if (mounted && _customCategoryId == option.id) {
        setState(() {
          _customCategoryId = null;
          _category = ChoreCategory.other;
        });
      }
    } on AppException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    // New: admins or allowed members. Edit: admins, or the member who
    // created it while members may manage chores.
    final isAdmin = widget.chore == null
        ? ref.watch(canDoProvider(MemberPermission.manageChores))
        : ref.canChange(MemberPermission.manageChores, widget.chore!.createdBy);
    final members = ref.watch(roommatesProvider).valueOrNull ?? const [];
    final categories =
        ref.watch(choreCategoriesProvider).valueOrNull ?? const [];

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Close',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text(_isEdit ? 'Edit Chore' : 'New Chore',
            style: AppTypography.sectionHeading),
      ),
      body: !isAdmin
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'Only admins, or members an admin has allowed, can add chores. Members can edit only their own.',
                  style: AppTypography.body,
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ElliMateTextField(
                      label: 'Chore title',
                      hint: 'e.g. Clean the kitchen',
                      controller: _title,
                      textCapitalization: TextCapitalization.sentences,
                      validator: (v) {
                        final t = v?.trim() ?? '';
                        if (t.isEmpty) return 'Title is required';
                        if (t.length > 120) {
                          return 'Keep it under 120 characters';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    ElliMateTextField(
                      label: 'Description (optional)',
                      hint: 'Any details roommates should know',
                      controller: _description,
                      maxLines: 3,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.newline,
                      validator: (v) => (v?.length ?? 0) > 1000
                          ? 'Keep it under 1000 characters'
                          : null,
                    ),
                    const SizedBox(height: 16),
                    Text('Category', style: AppTypography.labelText),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in ChoreCategory.builtIn)
                          _OptionChip(
                            label: c.displayName,
                            icon: c.icon,
                            selected:
                                _customCategoryId == null && c == _category,
                            onTap: () => setState(() {
                              _category = c;
                              _customCategoryId = null;
                            }),
                          ),
                        for (final o in categories)
                          _OptionChip(
                            label: o.name,
                            icon: ChoreCategory.custom.icon,
                            selected: _customCategoryId == o.id,
                            onTap: () => setState(() {
                              _category = ChoreCategory.custom;
                              _customCategoryId = o.id;
                            }),
                            onLongPress: () => _deleteCategory(o),
                          ),
                        _OptionChip(
                          label: 'New category',
                          icon: Icons.add_rounded,
                          selected: false,
                          onTap: _addCategory,
                        ),
                      ],
                    ),
                    if (categories.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Press and hold a category you added to delete it.',
                        style: AppTypography.caption,
                      ),
                    ],
                    const SizedBox(height: 20),
                    Text('Assign to', style: AppTypography.labelText),
                    const SizedBox(height: 8),
                    _PickerField(
                      icon: _assignees.isEmpty
                          ? Icons.groups_rounded
                          : Icons.person_outline_rounded,
                      text: _assigneeSummary(members),
                      onTap: () => _pickAssignees(members),
                    ),
                    const SizedBox(height: 20),
                    Text('Due', style: AppTypography.labelText),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _PickerField(
                            icon: Icons.calendar_today_rounded,
                            text: DateFormat('EEE d MMM yyyy').format(_dueDate),
                            onTap: _pickDate,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _PickerField(
                            icon: Icons.schedule_rounded,
                            text: _dueTime == null
                                ? 'Any time'
                                : formatTime12(DateTime(2000, 1, 1,
                                    _dueTime!.hour, _dueTime!.minute)),
                            placeholder: _dueTime == null,
                            onTap: _pickTime,
                            onClear: _dueTime == null
                                ? null
                                : () => setState(() => _dueTime = null),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Text('Repeat', style: AppTypography.labelText),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final r in ChoreRecurrence.values)
                          _OptionChip(
                            label: r.displayName,
                            selected: r == _recurrence,
                            onTap: () => setState(() => _recurrence = r),
                          ),
                      ],
                    ),
                    if (_recurrence != ChoreRecurrence.none) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Text('Every', style: AppTypography.body),
                          IconButton(
                            tooltip: 'Less often',
                            onPressed: _interval > 1
                                ? () => setState(() => _interval--)
                                : null,
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          Text('$_interval', style: AppTypography.bodySemiBold),
                          IconButton(
                            tooltip: 'More',
                            onPressed: _interval < 365
                                ? () => setState(() => _interval++)
                                : null,
                            icon: const Icon(Icons.add_circle_outline),
                          ),
                          Text(
                            _interval == 1
                                ? _recurrence.unit
                                : '${_recurrence.unit}s',
                            style: AppTypography.body,
                          ),
                        ],
                      ),
                      Text(
                        'The next one is added automatically once this one is done or its due date passes.',
                        style: AppTypography.caption,
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.error.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _error!,
                          style: AppTypography.small
                              .copyWith(color: AppColors.error),
                        ),
                      ),
                    ],
                    const SizedBox(height: 32),
                    ElliMateButton(
                      label: _isEdit ? 'Save Chore' : 'Add Chore',
                      onPressed: _save,
                      isLoading: _isSaving,
                      icon: Icons.check_rounded,
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _OptionChip extends StatelessWidget {
  const _OptionChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.onLongPress,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? AppColors.white : AppColors.primaryNavy;
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppColors.primaryCoral : AppColors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? AppColors.primaryCoral : AppColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: fg),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: AppTypography.small.copyWith(
                  color: fg,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PickerField extends StatelessWidget {
  const _PickerField({
    required this.icon,
    required this.text,
    required this.onTap,
    this.onClear,
    this.placeholder = false,
  });
  final IconData icon;
  final String text;
  final VoidCallback onTap;
  final VoidCallback? onClear;
  final bool placeholder;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: AppColors.secondaryText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.body.copyWith(
                    color: placeholder
                        ? AppColors.secondaryText.withValues(alpha: 0.7)
                        : AppColors.primaryNavy,
                  ),
                ),
              ),
              if (onClear != null)
                GestureDetector(
                  onTap: onClear,
                  child: const Icon(Icons.close_rounded,
                      size: 18, color: AppColors.secondaryText),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
