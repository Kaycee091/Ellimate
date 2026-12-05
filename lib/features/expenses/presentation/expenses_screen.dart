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
import '../../../shared/models/expense.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../roommates/presentation/roommates_screen.dart';
import '../../../shared/models/member_permissions.dart';

/// The apartment's expenses, kept live with Supabase Realtime.
final expensesProvider = FutureProvider<List<Expense>>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return [];
  final repo = ref.read(expensesRepositoryProvider);
  final client = ref.read(supabaseClientProvider);
  final channel = repo.subscribe(
    apartmentId: apartment.id,
    onChange: () => ref.invalidateSelf(),
  );
  ref.onDispose(() => client.removeChannel(channel));
  return repo.fetchExpenses(apartment.id);
});

/// Roommates by user id.
final expenseMembersProvider = Provider<Map<String, ApartmentMember>>((ref) {
  final members = ref.watch(roommatesProvider).valueOrNull ?? const [];
  return {for (final m in members) m.userId: m};
});

String memberName(
    Map<String, ApartmentMember> members, String? id, String? me) {
  if (id == null) return 'Deleted account';
  if (id == me) return 'You';
  return members[id]?.profile?.name ?? 'Former roommate';
}

String formatDue(DateTime d) {
  final now = DateTime.now();
  final diff = d.difference(DateTime(now.year, now.month, now.day)).inDays;
  return switch (diff) {
    0 => 'Today',
    1 => 'Tomorrow',
    -1 => 'Yesterday',
    _ => DateFormat('EEE d MMM yyyy').format(d),
  };
}

enum _Filter {
  all('All'),
  mine('My share'),
  outstanding('Outstanding'),
  toVerify('To verify');

  const _Filter(this.label);
  final String label;
}

class ExpensesScreen extends ConsumerStatefulWidget {
  const ExpensesScreen({super.key});

  @override
  ConsumerState<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends ConsumerState<ExpensesScreen> {
  _Filter _filter = _Filter.all;

  List<Expense> _apply(List<Expense> list, String? me) => switch (_filter) {
        _Filter.all => list,
        _Filter.mine => list.where((e) => e.owedBy(me) > 0).toList(),
        _Filter.outstanding =>
          list.where((e) => e.outstandingFor(me) > 0).toList(),
        _Filter.toVerify => list.where((e) => e.pendingCount > 0).toList(),
      };

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(expensesProvider);
    final isAdmin = ref.watch(isAdminProvider);
    // Admins, or members when an admin allows it. Verifying stays with admins.
    final canCreate = ref.watch(canDoProvider(MemberPermission.createExpenses));
    final me = ref.watch(currentUserIdProvider);
    ref.watch(roommatesProvider);

    Future<void> refresh() async {
      ref.invalidate(expensesProvider);
      ref.invalidate(roommatesProvider);
      await ref.read(expensesProvider.future);
    }

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/home'),
        ),
        title: Text('Shared Expenses', style: AppTypography.sectionHeading),
      ),
      floatingActionButton: canCreate
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/expenses/new'),
              backgroundColor: AppColors.primaryCoral,
              foregroundColor: AppColors.white,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add expense'),
            )
          : null,
      body: async.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: friendlyError(e),
          onRetry: () => ref.invalidate(expensesProvider),
        ),
        data: (expenses) {
          final totals = ExpenseTotals.compute(expenses, me);
          final upcoming = expenses
              .where((e) => e.dueDate != null && e.outstandingFor(me) > 0)
              .toList()
            ..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
          final shown = _apply(expenses, me);
          final toVerify = expenses.fold<int>(0, (a, e) => a + e.pendingCount);

          return RefreshIndicator(
            color: AppColors.primaryCoral,
            onRefresh: refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                if (expenses.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 60),
                    child: ElliMateEmptyState(
                      icon: Icons.account_balance_wallet_outlined,
                      title: 'No shared expenses yet',
                      subtitle: canCreate
                          ? 'Tap "Add expense" to split a bill.'
                          : 'Bills added by your admins will appear here.',
                    ),
                  )
                else ...[
                  for (final t in totals.values) ...[
                    _Dashboard(
                      totals: t,
                      members: ref.watch(expenseMembersProvider),
                      me: me,
                      multiCurrency: totals.length > 1,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (isAdmin && toVerify > 0) ...[
                    _Banner(
                      icon: Icons.fact_check_outlined,
                      text: toVerify == 1
                          ? '1 payment is waiting for your verification.'
                          : '$toVerify payments are waiting for your verification.',
                      onTap: () => setState(() => _filter = _Filter.toVerify),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (upcoming.isNotEmpty) ...[
                    Text('Upcoming deadlines',
                        style: AppTypography.bodySemiBold),
                    const SizedBox(height: 8),
                    for (final e in upcoming.take(3))
                      _DeadlineRow(expense: e, me: me),
                    const SizedBox(height: 12),
                  ],
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final f in _Filter.values)
                          if (f != _Filter.toVerify || isAdmin)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(f.label),
                                selected: _filter == f,
                                selectedColor: AppColors.lightCoral,
                                onSelected: (_) => setState(() => _filter = f),
                              ),
                            ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (shown.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: Text(
                        'Nothing here.',
                        textAlign: TextAlign.center,
                        style: AppTypography.small,
                      ),
                    )
                  else
                    for (final e in shown) ...[
                      ExpenseCard(expense: e),
                      const SizedBox(height: 10),
                    ],
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Dashboard extends StatefulWidget {
  const _Dashboard({
    required this.totals,
    required this.members,
    required this.me,
    required this.multiCurrency,
  });
  final ExpenseTotals totals;
  final Map<String, ApartmentMember> members;
  final String? me;
  final bool multiCurrency;

  @override
  State<_Dashboard> createState() => _DashboardState();
}

/// Totals of one currency (currencies are never added together).
class _DashboardState extends State<_Dashboard> {
  bool _showMembers = false;

  ExpenseTotals get totals => widget.totals;

  @override
  Widget build(BuildContext context) {
    final c = totals.currency;
    Widget tile(String label, int amount, Color color) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: AppTypography.caption),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(Money.format(amount, c),
                      style: AppTypography.bodySemiBold.copyWith(color: color)),
                ),
              ],
            ),
          ),
        );

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.lightBorder),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              widget.multiCurrency
                  ? 'Total apartment expenses in $c'
                  : 'Total apartment expenses',
              style: AppTypography.small),
          const SizedBox(height: 2),
          Text(Money.format(totals.total, c),
              style: AppTypography.sectionHeading),
          if (totals.memberShare.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '${Money.format(totals.apartmentPaidCapped, c)} paid · '
              '${Money.format(totals.apartmentOutstanding, c)} still owed',
              style: AppTypography.caption,
            ),
          ],
          const SizedBox(height: 12),
          Row(children: [
            tile('Your share', totals.myShare, AppColors.primaryNavy),
            const SizedBox(width: 8),
            tile('Paid (verified)', totals.myPaid, AppColors.success),
            const SizedBox(width: 8),
            tile('Outstanding', totals.myOutstanding, AppColors.error),
          ]),
          if (totals.myPending > 0) ...[
            const SizedBox(height: 8),
            Text(
              '${Money.format(totals.myPending, c)} awaiting verification by an admin.',
              style: AppTypography.caption,
            ),
          ],
          if (totals.memberShare.isNotEmpty) ...[
            const SizedBox(height: 4),
            InkWell(
              onTap: () => setState(() => _showMembers = !_showMembers),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(children: [
                  Text('Contributions by member',
                      style: AppTypography.smallMedium),
                  const Spacer(),
                  Icon(_showMembers
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded),
                ]),
              ),
            ),
            if (_showMembers)
              for (final u in (totals.memberShare.keys.toList()
                ..sort((a, b) => totals
                    .outstandingOf(b)
                    .compareTo(totals.outstandingOf(a)))))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(children: [
                    Expanded(
                      child: Text(memberName(widget.members, u, widget.me),
                          style: AppTypography.small),
                    ),
                    Text(
                      '${Money.format(totals.memberPaid[u] ?? 0, c)} of '
                      '${Money.format(totals.memberShare[u] ?? 0, c)}',
                      style: AppTypography.caption,
                    ),
                    const SizedBox(width: 8),
                    if (totals.outstandingOf(u) == 0)
                      const StatusPill(label: 'Paid', color: AppColors.success)
                    else if ((totals.memberPending[u] ?? 0) > 0)
                      const StatusPill(
                          label: 'To verify', color: AppColors.warning)
                    else
                      const StatusPill(label: 'Owes', color: AppColors.error),
                  ]),
                ),
          ],
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text, this.onTap});
  final IconData icon;
  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.warning.withValues(alpha: 0.15),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Icon(icon, color: AppColors.primaryNavy),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: AppTypography.small)),
            const Icon(Icons.chevron_right_rounded),
          ]),
        ),
      ),
    );
  }
}

class _DeadlineRow extends StatelessWidget {
  const _DeadlineRow({required this.expense, required this.me});
  final Expense expense;
  final String? me;

  @override
  Widget build(BuildContext context) {
    final overdue = expense.isOverdue();
    return InkWell(
      onTap: () => context.push('/expenses/${expense.id}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Icon(Icons.event_rounded,
              size: 18,
              color: overdue ? AppColors.error : AppColors.secondaryText),
          const SizedBox(width: 8),
          Expanded(
            child: Text('${expense.title} · ${formatDue(expense.dueDate!)}',
                style: AppTypography.small
                    .copyWith(color: overdue ? AppColors.error : null),
                overflow: TextOverflow.ellipsis),
          ),
          Text(Money.format(expense.outstandingFor(me), expense.currency),
              style: AppTypography.smallMedium),
        ]),
      ),
    );
  }
}

/// Status of the viewer's own share.
({String label, Color color})? myShareStatus(Expense e, String? me) {
  final owed = e.owedBy(me);
  if (owed == 0) return null;
  final paid = e.paidBy(me);
  if (paid >= owed) return (label: 'Paid', color: AppColors.success);
  if (e.pendingBy(me) > 0) {
    return (label: 'Awaiting verification', color: AppColors.warning);
  }
  if (e.isOverdue()) return (label: 'Overdue', color: AppColors.error);
  if (paid > 0) return (label: 'Partly paid', color: AppColors.warning);
  return (label: 'Outstanding', color: AppColors.error);
}

class ExpenseCard extends ConsumerWidget {
  const ExpenseCard({super.key, required this.expense});
  final Expense expense;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(currentUserIdProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final status = myShareStatus(expense, me);
    final e = expense;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => context.push('/expenses/${e.id}'),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.cardSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.lightBorder),
            boxShadow: AppColors.cardShadow,
          ),
          child: Row(children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.lightCoral,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(e.category.icon, color: AppColors.primaryCoral),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(e.title,
                      style: AppTypography.bodySemiBold,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(
                    [
                      e.category.displayName,
                      if (e.dueDate != null) 'Due ${formatDue(e.dueDate!)}',
                    ].join(' · '),
                    style: AppTypography.small,
                  ),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 4, children: [
                    if (status != null)
                      StatusPill(
                          label:
                              '${status.label} · ${Money.format(e.owedBy(me), e.currency)}',
                          color: status.color),
                    if (isAdmin && e.pendingCount > 0)
                      StatusPill(
                          label: '${e.pendingCount} to verify',
                          color: AppColors.purple),
                  ]),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(Money.format(e.totalMinor, e.currency),
                style: AppTypography.bodySemiBold),
          ]),
        ),
      ),
    );
  }
}

class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.color});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(label,
            style: AppTypography.caption
                .copyWith(color: color, fontWeight: FontWeight.w600)),
      );
}
