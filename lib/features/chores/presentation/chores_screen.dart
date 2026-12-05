import 'package:flutter/material.dart';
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
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../roommates/presentation/roommates_screen.dart';
import '../../../shared/models/member_permissions.dart';

/// All chores of the current apartment, kept live with Supabase Realtime.
final choresProvider = FutureProvider<List<Chore>>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return [];

  final repo = ref.read(choresRepositoryProvider);
  final client = ref.read(supabaseClientProvider);
  final channel = repo.subscribe(
    apartmentId: apartment.id,
    onChange: () => ref.invalidateSelf(),
  );
  ref.onDispose(() => client.removeChannel(channel));

  await repo.refreshSchedule(apartment.id);
  return repo.fetchChores(apartment.id);
});

/// The apartment's own chore categories.
final choreCategoriesProvider =
    FutureProvider<List<ChoreCategoryOption>>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return [];
  return ref.read(choresRepositoryProvider).fetchCategories(apartment.id);
});

/// Completion history, newest first. Reloads whenever the chores change.
final choreHistoryProvider = FutureProvider<List<ChoreCompletion>>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return [];
  // Completing / undoing a chore updates the chores list via realtime.
  ref.watch(choresProvider);
  return ref.read(choresRepositoryProvider).fetchHistory(apartment.id);
});

/// Roommates by user id, for showing who is responsible.
final choreMembersProvider = Provider<Map<String, ApartmentMember>>((ref) {
  final members = ref.watch(roommatesProvider).valueOrNull ?? const [];
  return {for (final m in members) m.userId: m};
});

enum _ChoreTab {
  all('All'),
  mine('My chores'),
  upcoming('Upcoming'),
  overdue('Overdue'),
  completed('Completed'),
  history('History');

  const _ChoreTab(this.label);
  final String label;
}

List<Chore> _filter(List<Chore> chores, _ChoreTab tab, String? userId) {
  final now = DateTime.now();
  int byDeadline(Chore a, Chore b) => a.deadline.compareTo(b.deadline);
  int byCompleted(Chore a, Chore b) =>
      (b.completedAt ?? b.updatedAt).compareTo(a.completedAt ?? a.updatedAt);

  final open = chores.where((c) => !c.isCompleted).toList()..sort(byDeadline);
  final done = chores.where((c) => c.isCompleted).toList()..sort(byCompleted);

  switch (tab) {
    case _ChoreTab.all:
      return [...open, ...done];
    case _ChoreTab.mine:
      bool mine(Chore c) => c.isAssignedTo(userId) || c.isForEveryone;
      return [...open.where(mine), ...done.where(mine)];
    case _ChoreTab.upcoming:
      return open.where((c) => !c.isOverdue(now)).toList();
    case _ChoreTab.overdue:
      return open.where((c) => c.isOverdue(now)).toList();
    case _ChoreTab.completed:
      return done;
    case _ChoreTab.history:
      return const [];
  }
}

class ChoresScreen extends ConsumerWidget {
  const ChoresScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final choresAsync = ref.watch(choresProvider);
    // Admins, or members when an admin allows it.
    final canCreate = ref.watch(canDoProvider(MemberPermission.manageChores));
    final userId = ref.watch(currentUserIdProvider);
    // Load roommate names and category names for the cards.
    ref.watch(roommatesProvider);
    ref.watch(choreCategoriesProvider);

    return DefaultTabController(
      length: _ChoreTab.values.length,
      child: Scaffold(
        backgroundColor: AppColors.creamBackground,
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_rounded),
            tooltip: 'Back',
            onPressed: () =>
                context.canPop() ? context.pop() : context.go('/home'),
          ),
          title: Text('Chores', style: AppTypography.sectionHeading),
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelColor: AppColors.primaryCoral,
            unselectedLabelColor: AppColors.secondaryText,
            indicatorColor: AppColors.primaryCoral,
            labelStyle:
                AppTypography.small.copyWith(fontWeight: FontWeight.w600),
            tabs: [
              for (final t in _ChoreTab.values)
                Tab(
                  child: choresAsync.maybeWhen(
                    data: (chores) {
                      if (t == _ChoreTab.history) return Text(t.label);
                      final n = _filter(chores, t, userId).length;
                      final highlight = t == _ChoreTab.overdue && n > 0;
                      return Text(
                        '${t.label} ($n)',
                        style: highlight
                            ? const TextStyle(color: AppColors.error)
                            : null,
                      );
                    },
                    orElse: () => Text(t.label),
                  ),
                ),
            ],
          ),
        ),
        floatingActionButton: canCreate
            ? FloatingActionButton.extended(
                onPressed: () => context.push('/chores/new'),
                backgroundColor: AppColors.primaryCoral,
                foregroundColor: AppColors.white,
                icon: const Icon(Icons.add_rounded),
                label: const Text('Add chore'),
              )
            : null,
        body: choresAsync.when(
          loading: () => const ElliMateLoading(),
          error: (e, _) => ElliMateErrorState(
            message: friendlyError(e),
            onRetry: () => ref.invalidate(choresProvider),
          ),
          data: (chores) => TabBarView(
            children: [
              for (final t in _ChoreTab.values)
                if (t == _ChoreTab.history)
                  const _HistoryList()
                else
                  _ChoreList(
                    chores: _filter(chores, t, userId),
                    tab: t,
                    isAdmin: canCreate,
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChoreList extends ConsumerWidget {
  const _ChoreList({
    required this.chores,
    required this.tab,
    required this.isAdmin,
  });

  final List<Chore> chores;
  final _ChoreTab tab;
  final bool isAdmin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> refresh() async {
      ref.invalidate(choresProvider);
      ref.invalidate(roommatesProvider);
      await ref.read(choresProvider.future);
    }

    if (chores.isEmpty) {
      final (title, subtitle) = switch (tab) {
        _ChoreTab.overdue => ('Nothing overdue', 'Great teamwork!'),
        _ChoreTab.completed => ('No completed chores yet', null),
        _ChoreTab.mine => ('No chores for you', 'Enjoy the free time.'),
        _ => (
            'No chores yet',
            isAdmin
                ? 'Tap "Add chore" to share the housework.'
                : 'Chores added by your admins will appear here.',
          ),
      };
      return RefreshIndicator(
        color: AppColors.primaryCoral,
        onRefresh: refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const SizedBox(height: 60),
            ElliMateEmptyState(
              icon: Icons.cleaning_services_outlined,
              title: title,
              subtitle: subtitle,
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: AppColors.primaryCoral,
      onRefresh: refresh,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
        itemCount: chores.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) => ChoreCard(chore: chores[i]),
      ),
    );
  }
}

// ----------------------------------------------------------------------
// Shared helpers
// ----------------------------------------------------------------------

String choreDueLabel(Chore chore) {
  final today = DateTime.now();
  final d = chore.dueDate;
  final diff = DateTime(d.year, d.month, d.day)
      .difference(DateTime(today.year, today.month, today.day))
      .inDays;
  final day = switch (diff) {
    0 => 'Today',
    1 => 'Tomorrow',
    -1 => 'Yesterday',
    _ => DateFormat('EEE d MMM').format(d),
  };
  final t = chore.dueTime;
  return t == null
      ? day
      : '$day, ${DateFormat('h:mm a').format(DateTime(2000, 1, 1, t.hour, t.minute))}';
}

({String label, Color color}) choreStatus(Chore chore) {
  if (chore.isCompleted) return (label: 'Completed', color: AppColors.success);
  if (chore.isOverdue()) return (label: 'Overdue', color: AppColors.error);
  return (label: 'Pending', color: AppColors.warning);
}

String assigneeName(
  Chore chore,
  Map<String, ApartmentMember> members,
  String? me,
) {
  if (chore.isForEveryone) return 'Everyone';
  final names = [
    // "You" first, then everyone else in a stable order.
    if (chore.isAssignedTo(me)) 'You',
    for (final id in chore.assignees)
      if (id != me) members[id]?.profile?.name ?? 'Former roommate',
  ];
  if (names.length <= 2) return names.join(' & ');
  return '${names.first} +${names.length - 1}';
}

/// The chore's category name, using the apartment's own categories.
String choreCategoryName(Chore chore, List<ChoreCategoryOption> categories) {
  if (chore.customCategoryId != null) {
    for (final c in categories) {
      if (c.id == chore.customCategoryId) return c.name;
    }
    return ChoreCategory.custom.displayName;
  }
  if (chore.category == ChoreCategory.custom) {
    return ChoreCategory.other.displayName;
  }
  return chore.category.displayName;
}

Future<void> toggleChore(
  BuildContext context,
  WidgetRef ref,
  Chore chore,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref
        .read(choresRepositoryProvider)
        .setCompleted(chore.id, !chore.isCompleted);
    ref.invalidate(choresProvider);
    ref.invalidate(choreHistoryProvider);
    messenger.showSnackBar(SnackBar(
      content: Text(chore.isCompleted
          ? '"${chore.title}" marked as not done.'
          : '"${chore.title}" completed. Nice work!'),
    ));
  } on AppException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

// ----------------------------------------------------------------------
// Card
// ----------------------------------------------------------------------

class ChoreCard extends ConsumerWidget {
  const ChoreCard({super.key, required this.chore});
  final Chore chore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(currentUserIdProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final members = ref.watch(choreMembersProvider);
    final status = choreStatus(chore);
    final canComplete = chore.canComplete(me, isAdmin: isAdmin);
    final who = assigneeName(chore, members, me);
    final member =
        chore.assignees.length == 1 ? members[chore.assignees.first] : null;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => showChoreDetails(context, chore),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.cardSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: status.label == 'Overdue'
                  ? AppColors.error.withValues(alpha: 0.35)
                  : AppColors.lightBorder,
            ),
            boxShadow: AppColors.cardShadow,
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.lightCoral,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(chore.category.icon,
                    color: AppColors.primaryCoral, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      chore.title,
                      style: AppTypography.bodySemiBold.copyWith(
                        decoration: chore.isCompleted
                            ? TextDecoration.lineThrough
                            : null,
                        color: chore.isCompleted
                            ? AppColors.secondaryText
                            : AppColors.primaryNavy,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        if (chore.assignees.length != 1)
                          const Icon(Icons.groups_rounded,
                              size: 16, color: AppColors.secondaryText)
                        else
                          ElliMateAvatar(
                            imageUrl: member?.profile?.avatarUrl,
                            name: member?.profile?.name ?? '?',
                            radius: 8,
                            fontSize: 8,
                            userId: member?.userId,
                          ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            who,
                            style: AppTypography.small,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Icon(Icons.schedule_rounded,
                            size: 14, color: AppColors.secondaryText),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            choreDueLabel(chore),
                            style: AppTypography.small,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _Chip(label: status.label, color: status.color),
                        if (chore.recurrence != ChoreRecurrence.none)
                          _Chip(
                            label: chore.recurrenceLabel,
                            color: AppColors.blue,
                            icon: Icons.repeat_rounded,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (canComplete)
                IconButton(
                  tooltip:
                      chore.isCompleted ? 'Mark as not done' : 'Mark as done',
                  onPressed: () => toggleChore(context, ref, chore),
                  icon: Icon(
                    chore.isCompleted
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: chore.isCompleted
                        ? AppColors.success
                        : AppColors.secondaryText,
                    size: 28,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.color, this.icon});
  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: AppTypography.caption
                .copyWith(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------
// Details sheet (complete / edit / reassign / delete)
// ----------------------------------------------------------------------

Future<void> showChoreDetails(BuildContext context, Chore chore) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.cardSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _ChoreDetailsSheet(choreId: chore.id, initial: chore),
  );
}

class _ChoreDetailsSheet extends ConsumerWidget {
  const _ChoreDetailsSheet({required this.choreId, required this.initial});
  final String choreId;
  final Chore initial;

  Future<void> _delete(BuildContext context, WidgetRef ref, Chore chore) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete chore?'),
        content: Text(
          chore.recurrence == ChoreRecurrence.none
              ? '"${chore.title}" will be removed for everyone.'
              : '"${chore.title}" will be removed for everyone and will stop repeating.',
        ),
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
    if (confirmed != true || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      await ref.read(choresRepositoryProvider).deleteChore(chore.id);
      ref.invalidate(choresProvider);
      navigator.pop();
      messenger.showSnackBar(const SnackBar(content: Text('Chore deleted.')));
    } on AppException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _reassign(
    BuildContext context,
    WidgetRef ref,
    Chore chore,
  ) async {
    final members = ref.read(roommatesProvider).valueOrNull ?? const [];
    // null = dismissed, empty = everyone
    final picked = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => AssigneePickerSheet(
        members: members,
        initial: chore.assignees,
        title: 'Reassign to',
      ),
    );
    if (picked == null || !context.mounted) return;
    final same = picked.toSet().length == chore.assignees.length &&
        picked.toSet().containsAll(chore.assignees);
    if (same) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(choresRepositoryProvider).reassign(chore, picked);
      ref.invalidate(choresProvider);
      messenger
          .showSnackBar(const SnackBar(content: Text('Chore reassigned.')));
    } on AppException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Follow live changes while the sheet is open.
    final chores = ref.watch(choresProvider).valueOrNull;
    final chore = chores == null
        ? initial
        : chores.where((c) => c.id == choreId).firstOrNull;
    if (chore == null) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('This chore was deleted.', textAlign: TextAlign.center),
        ),
      );
    }

    final me = ref.watch(currentUserIdProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final members = ref.watch(choreMembersProvider);
    final categories =
        ref.watch(choreCategoriesProvider).valueOrNull ?? const [];
    final status = choreStatus(chore);
    final completer = chore.completedBy == null
        ? null
        : chore.completedBy == me
            ? 'You'
            : members[chore.completedBy]?.profile?.name ?? 'A former roommate';

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Icon(chore.category.icon, color: AppColors.primaryCoral),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(choreCategoryName(chore, categories),
                      style: AppTypography.small,
                      overflow: TextOverflow.ellipsis),
                ),
                const Spacer(),
                _Chip(label: status.label, color: status.color),
              ],
            ),
            const SizedBox(height: 10),
            Text(chore.title, style: AppTypography.sectionHeading),
            if (chore.description != null) ...[
              const SizedBox(height: 8),
              Text(
                chore.description!,
                style: AppTypography.body
                    .copyWith(color: AppColors.secondaryText, height: 1.5),
              ),
            ],
            const SizedBox(height: 16),
            _DetailRow(
              icon: Icons.person_outline_rounded,
              label: 'Responsible',
              value: assigneeName(chore, members, me),
            ),
            _DetailRow(
              icon: Icons.event_rounded,
              label: 'Due',
              value: choreDueLabel(chore),
            ),
            _DetailRow(
              icon: Icons.repeat_rounded,
              label: 'Repeats',
              value: chore.recurrenceLabel,
            ),
            if (chore.isCompleted && completer != null)
              _DetailRow(
                icon: Icons.check_circle_outline_rounded,
                label: 'Completed',
                value:
                    '$completer · ${DateFormat('d MMM, h:mm a').format(chore.completedAt!.toLocal())}',
              ),
            const SizedBox(height: 20),
            if (chore.canComplete(me, isAdmin: isAdmin))
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: chore.isCompleted
                        ? AppColors.white
                        : AppColors.primaryCoral,
                    foregroundColor: chore.isCompleted
                        ? AppColors.primaryNavy
                        : AppColors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: chore.isCompleted
                          ? const BorderSide(color: AppColors.border)
                          : BorderSide.none,
                    ),
                  ),
                  onPressed: () => toggleChore(context, ref, chore),
                  icon: Icon(chore.isCompleted
                      ? Icons.undo_rounded
                      : Icons.check_rounded),
                  label: Text(
                      chore.isCompleted ? 'Mark as not done' : 'Mark as done'),
                ),
              )
            else
              Text(
                'Only ${assigneeName(chore, members, me)} or an admin can complete this chore.',
                style: AppTypography.small,
              ),
            if (ref.canChange(MemberPermission.manageChores, chore.createdBy)) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        context.push('/chores/edit', extra: chore);
                      },
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('Edit'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _reassign(context, ref, chore),
                      icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                      label: const Text('Reassign'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.error,
                      ),
                      onPressed: () => _delete(context, ref, chore),
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('Delete'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
  });
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppColors.secondaryText),
          const SizedBox(width: 10),
          SizedBox(
            width: 96,
            child: Text(label, style: AppTypography.small),
          ),
          Expanded(child: Text(value, style: AppTypography.bodyMedium)),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------
// Assignee picker (several roommates, or nobody = everyone)
// ----------------------------------------------------------------------

/// Returns the chosen user ids (empty = everyone), or null when dismissed.
class AssigneePickerSheet extends StatefulWidget {
  const AssigneePickerSheet({
    super.key,
    required this.members,
    required this.initial,
    this.title = 'Assign to',
  });
  final List<ApartmentMember> members;
  final List<String> initial;
  final String title;

  @override
  State<AssigneePickerSheet> createState() => _AssigneePickerSheetState();
}

class _AssigneePickerSheetState extends State<AssigneePickerSheet> {
  late final Set<String> _selected = {
    // Drop people who have left the apartment.
    for (final id in widget.initial)
      if (widget.members.any((m) => m.userId == id)) id,
  };

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Row(
                children: [
                  Expanded(
                    child:
                        Text(widget.title, style: AppTypography.sectionHeading),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context, _selected.toList()),
                    child: const Text('Done'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Pick one or more roommates, or Everyone.',
                style: AppTypography.small,
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  CheckboxListTile(
                    value: _selected.isEmpty,
                    activeColor: AppColors.primaryCoral,
                    secondary: const CircleAvatar(
                      backgroundColor: AppColors.lightCoral,
                      child: Icon(Icons.groups_rounded,
                          color: AppColors.primaryCoral),
                    ),
                    title: const Text('Everyone'),
                    subtitle: const Text('Any roommate can complete it'),
                    onChanged: (_) => setState(_selected.clear),
                  ),
                  for (final m in widget.members)
                    CheckboxListTile(
                      value: _selected.contains(m.userId),
                      activeColor: AppColors.primaryCoral,
                      secondary: ElliMateAvatar(
                        imageUrl: m.profile?.avatarUrl,
                        name: m.profile?.name ?? '?',
                      ),
                      title: Text(m.profile?.name ?? 'Roommate'),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _selected.add(m.userId);
                        } else {
                          _selected.remove(m.userId);
                        }
                      }),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------
// History tab
// ----------------------------------------------------------------------

class _HistoryList extends ConsumerWidget {
  const _HistoryList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyAsync = ref.watch(choreHistoryProvider);
    final members = ref.watch(choreMembersProvider);
    final me = ref.watch(currentUserIdProvider);

    Future<void> refresh() async {
      ref.invalidate(choreHistoryProvider);
      await ref.read(choreHistoryProvider.future);
    }

    return historyAsync.when(
      loading: () => const ElliMateLoading(),
      error: (e, _) => ElliMateErrorState(
        message: friendlyError(e),
        onRetry: () => ref.invalidate(choreHistoryProvider),
      ),
      data: (items) {
        if (items.isEmpty) {
          return RefreshIndicator(
            color: AppColors.primaryCoral,
            onRefresh: refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: const [
                SizedBox(height: 60),
                ElliMateEmptyState(
                  icon: Icons.history_rounded,
                  title: 'No history yet',
                  subtitle: 'Completed chores are recorded here.',
                ),
              ],
            ),
          );
        }
        return RefreshIndicator(
          color: AppColors.primaryCoral,
          onRefresh: refresh,
          child: ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (_, i) {
              final h = items[i];
              final who = h.completedBy == null
                  ? 'A former roommate'
                  : h.completedBy == me
                      ? 'You'
                      : members[h.completedBy]?.profile?.name ??
                          'A former roommate';
              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.cardSurface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.lightBorder),
                ),
                child: Row(
                  children: [
                    Icon(
                      h.wasUndone
                          ? Icons.undo_rounded
                          : Icons.check_circle_rounded,
                      color: h.wasUndone
                          ? AppColors.secondaryText
                          : AppColors.success,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            h.title,
                            style: AppTypography.bodySemiBold.copyWith(
                              decoration: h.wasUndone
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$who · ${DateFormat('EEE d MMM, h:mm a').format(h.completedAt.toLocal())}'
                            '${h.wasUndone ? ' · undone' : ''}',
                            style: AppTypography.small,
                          ),
                        ],
                      ),
                    ),
                    Text(
                      'Due ${DateFormat('d MMM').format(h.dueDate)}',
                      style: AppTypography.caption,
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}
