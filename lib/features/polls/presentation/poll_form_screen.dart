import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/poll.dart';
import '../../../shared/widgets/digital_time_picker.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../../../shared/widgets/ellimate_states.dart';
import 'polls_providers.dart';
import '../../../shared/models/member_permissions.dart';

/// Create a poll, or edit one that has not closed. Once people have voted
/// only the title, description, category and closing time can change.
class PollFormScreen extends ConsumerWidget {
  const PollFormScreen({super.key, this.pollId});
  final String? pollId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget locked() => Scaffold(
          appBar: AppBar(),
          body: const ElliMateEmptyState(
            icon: Icons.lock_outline_rounded,
            title: 'Not allowed',
            subtitle: 'Only admins, or members an admin has allowed, can create '
                'polls. Members can edit only their own.',
          ),
        );
    if (!ref.watch(canDoProvider(MemberPermission.createPolls))) return locked();
    if (pollId == null) return const _PollForm();
    final poll = ref.watch(pollProvider(pollId!));
    return poll.when(
      loading: () => const Scaffold(body: ElliMateLoading()),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: ElliMateErrorState(message: friendlyError(e)),
      ),
      data: (p) => ref.canChange(MemberPermission.createPolls, p.createdBy)
          ? _PollForm(poll: p)
          : locked(),
    );
  }
}

class _PollForm extends ConsumerStatefulWidget {
  const _PollForm({this.poll});
  final Poll? poll;

  @override
  ConsumerState<_PollForm> createState() => _PollFormState();
}

class _PollFormState extends ConsumerState<_PollForm> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _description;
  final List<TextEditingController> _options = [];
  late PollCategory _category;
  String? _customCategoryId;
  late bool _anonymous;
  late bool _allowChange;
  late ResultsVisibility _visibility;
  DateTime? _expiresAt;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.poll != null;
  bool get _locked => (widget.poll?.totalVotes ?? 0) > 0;

  @override
  void initState() {
    super.initState();
    final p = widget.poll;
    _title = TextEditingController(text: p?.title ?? '');
    _description = TextEditingController(text: p?.description ?? '');
    final labels = p?.options.map((o) => o.label).toList() ?? ['', ''];
    for (final l in labels) {
      _options.add(TextEditingController(text: l));
    }
    _category = p?.category ?? PollCategory.apartmentDecisions;
    _customCategoryId = p?.customCategoryId;
    _anonymous = p?.isAnonymous ?? false;
    _allowChange = p?.allowVoteChange ?? true;
    _visibility = p?.resultsVisibility ?? ResultsVisibility.always;
    _expiresAt = p?.expiresAt?.toLocal();
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    for (final c in _options) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickExpiry() async {
    final picked = await pickDateTime(
      context,
      initial: _expiresAt ?? DateTime.now().add(const Duration(days: 1)),
      dateHelpText: 'Voting closes on',
      timeHelpText: 'Voting closes at',
      mustBeFuture: true,
    );
    if (picked != null) setState(() => _expiresAt = picked);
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
          decoration: const InputDecoration(hintText: 'e.g. Garden'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Add')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    try {
      final apartment = await ref.read(currentApartmentProvider.future);
      final userId = ref.read(currentUserIdProvider);
      if (apartment == null || userId == null) return;
      final c = await ref
          .read(pollsRepositoryProvider)
          .addCategory(apartment.id, userId, name);
      ref.invalidate(pollCategoriesProvider);
      setState(() {
        _category = PollCategory.custom;
        _customCategoryId = c.id;
      });
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  String? _optionsError() {
    final labels =
        _options.map((c) => c.text.trim()).where((l) => l.isNotEmpty).toList();
    if (labels.length < 2) return 'Add at least 2 options.';
    if (labels.map((l) => l.toLowerCase()).toSet().length != labels.length) {
      return 'Each option must be different.';
    }
    return null;
  }

  Future<void> _save({required bool publish}) async {
    setState(() => _error = null);
    if (!_formKey.currentState!.validate()) return;
    final optErr = _optionsError();
    if (optErr != null) {
      setState(() => _error = optErr);
      return;
    }
    if (_expiresAt != null && !_expiresAt!.isAfter(DateTime.now())) {
      setState(() => _error = 'The closing time must be in the future.');
      return;
    }
    if (_category == PollCategory.custom && _customCategoryId == null) {
      setState(() => _error = 'Choose a category.');
      return;
    }
    setState(() => _saving = true);
    try {
      final apartment = await ref.read(currentApartmentProvider.future);
      if (apartment == null) {
        throw const AppException(message: 'Join an apartment first.');
      }
      final id = await ref.read(pollsRepositoryProvider).savePoll(
            apartmentId: apartment.id,
            pollId: widget.poll?.id,
            title: _title.text,
            description: _description.text,
            options: _options
                .map((c) => c.text.trim())
                .where((l) => l.isNotEmpty)
                .toList(),
            category: _category,
            customCategoryId: _customCategoryId,
            isAnonymous: _anonymous,
            allowVoteChange: _allowChange,
            resultsVisibility: _visibility,
            expiresAt: _expiresAt,
            activate: publish,
          );
      await ref.read(pollsProvider.notifier).refresh();
      ref.invalidate(pollResultsProvider(id));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(publish
            ? 'Poll published. Members have been notified.'
            : _isEdit
                ? 'Poll saved.'
                : 'Draft saved. Publish it when you are ready.'),
      ));
      if (_isEdit) {
        goBackOrHome(context);
      } else {
        context.pushReplacement('/polls/$id');
      }
    } on AppException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final customs = ref.watch(pollCategoriesProvider).valueOrNull ?? const [];
    final isDraft =
        widget.poll == null || widget.poll!.status == PollStatus.draft;

    String categoryValue = _category == PollCategory.custom
        ? 'custom:${_customCategoryId ?? ''}'
        : _category.key;
    final categoryItems = <DropdownMenuItem<String>>[
      for (final c in PollCategory.builtIn)
        DropdownMenuItem(
          value: c.key,
          child: Row(children: [
            Icon(c.icon, size: 18, color: AppColors.primaryNavy),
            const SizedBox(width: 8),
            Text(c.label),
          ]),
        ),
      for (final c in customs)
        DropdownMenuItem(
          value: 'custom:${c.id}',
          child: Row(children: [
            const Icon(Icons.label_outline_rounded,
                size: 18, color: AppColors.primaryNavy),
            const SizedBox(width: 8),
            Text(c.name),
          ]),
        ),
      const DropdownMenuItem(
        value: '__add__',
        child: Row(children: [
          Icon(Icons.add_rounded, size: 18, color: AppColors.primaryCoral),
          SizedBox(width: 8),
          Text('Add a category…'),
        ]),
      ),
    ];
    if (!categoryItems.any((i) => i.value == categoryValue)) {
      categoryValue = PollCategory.other.key;
    }

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Cancel',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text(_isEdit ? 'Edit poll' : 'New poll',
            style: AppTypography.sectionHeading),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TextFormField(
              controller: _title,
              maxLength: 150,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Question',
                hintText: 'e.g. Should we get a new vacuum cleaner?',
              ),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter the question' : null,
            ),
            const SizedBox(height: 8),
            TextFormField(
              controller: _description,
              maxLength: 1000,
              minLines: 2,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Description (optional)',
              ),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: categoryValue,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Category'),
              items: categoryItems,
              onChanged: (v) {
                if (v == null) return;
                if (v == '__add__') {
                  _addCategory();
                  return;
                }
                setState(() {
                  if (v.startsWith('custom:')) {
                    _category = PollCategory.custom;
                    _customCategoryId = v.substring(7);
                  } else {
                    _category = PollCategory.fromKey(v);
                    _customCategoryId = null;
                  }
                });
              },
            ),
            const SizedBox(height: 20),
            Text('Options', style: AppTypography.sectionHeading),
            if (_locked)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'People have voted, so the options and voting rules are locked.',
                  style: AppTypography.small,
                ),
              ),
            const SizedBox(height: 8),
            for (var i = 0; i < _options.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        key: ObjectKey(_options[i]),
                        controller: _options[i],
                        enabled: !_locked,
                        maxLength: 100,
                        decoration: InputDecoration(
                          labelText: 'Option ${i + 1}',
                          counterText: '',
                        ),
                      ),
                    ),
                    if (!_locked && _options.length > 2)
                      IconButton(
                        tooltip: 'Remove option',
                        icon: const Icon(Icons.remove_circle_outline_rounded,
                            color: AppColors.error),
                        onPressed: () => setState(() {
                          _options.removeAt(i).dispose();
                        }),
                      ),
                  ],
                ),
              ),
            if (!_locked && _options.length < 10)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      setState(() => _options.add(TextEditingController())),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add option'),
                ),
              ),
            const SizedBox(height: 12),
            Text('Voting rules', style: AppTypography.sectionHeading),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Anonymous voting'),
              subtitle: const Text(
                  'Nobody, not even admins, can see who voted for what'),
              value: _anonymous,
              onChanged: _locked ? null : (v) => setState(() => _anonymous = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Allow changing votes'),
              subtitle: const Text(
                  'Members can switch to another option while the poll is open'),
              value: _allowChange,
              onChanged:
                  _locked ? null : (v) => setState(() => _allowChange = v),
            ),
            const SizedBox(height: 4),
            Text('Show results', style: AppTypography.bodySemiBold),
            Opacity(
              opacity: _locked ? 0.5 : 1,
              child: IgnorePointer(
                ignoring: _locked,
                child: RadioGroup<ResultsVisibility>(
                  groupValue: _visibility,
                  onChanged: (x) {
                    if (x != null) setState(() => _visibility = x);
                  },
                  child: Column(
                    children: [
                      for (final v in ResultsVisibility.values)
                        RadioListTile<ResultsVisibility>(
                          contentPadding: EdgeInsets.zero,
                          value: v,
                          title: Text(v.label),
                          subtitle: Text(v.description),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text('Closing time', style: AppTypography.sectionHeading),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Close automatically'),
              subtitle: Text(_expiresAt == null
                  ? 'Stays open until an admin closes it'
                  : 'Closes ${formatDateTime12(_expiresAt!)}'),
              value: _expiresAt != null,
              onChanged: (on) {
                if (on) {
                  _pickExpiry();
                } else {
                  setState(() => _expiresAt = null);
                }
              },
            ),
            if (_expiresAt != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _pickExpiry,
                  icon: const Icon(Icons.schedule_rounded),
                  label: const Text('Change date and time'),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!,
                  style: AppTypography.small.copyWith(color: AppColors.error)),
            ],
            const SizedBox(height: 24),
            if (isDraft) ...[
              ElliMateButton(
                label: 'Publish poll',
                isLoading: _saving,
                onPressed: _saving ? null : () => _save(publish: true),
              ),
              const SizedBox(height: 10),
              ElliMateOutlinedButton(
                label: _isEdit ? 'Save draft' : 'Save as draft',
                onPressed: _saving ? null : () => _save(publish: false),
              ),
            ] else
              ElliMateButton(
                label: 'Save changes',
                isLoading: _saving,
                onPressed: _saving ? null : () => _save(publish: false),
              ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
