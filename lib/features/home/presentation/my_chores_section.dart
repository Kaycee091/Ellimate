import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/chore.dart';
import '../../chores/presentation/chores_screen.dart';

/// Pending chores assigned to the signed-in user, overdue first. Kept live
/// by the chores Realtime subscription.
final myPendingChoresProvider = Provider<List<Chore>>((ref) {
  final me = ref.watch(currentUserIdProvider);
  final chores = ref.watch(choresProvider).valueOrNull ?? const [];
  final now = DateTime.now();
  final mine = chores
      .where((c) => !c.isCompleted && !c.isForEveryone && c.isAssignedTo(me))
      .toList()
    ..sort((a, b) {
      final ao = a.isOverdue(now), bo = b.isOverdue(now);
      if (ao != bo) return ao ? -1 : 1;
      return a.deadline.compareTo(b.deadline);
    });
  return mine;
});

/// "Your chores" at the top of Home, with a one-tap Done button.
class MyChoresSection extends ConsumerStatefulWidget {
  const MyChoresSection({super.key});

  @override
  ConsumerState<MyChoresSection> createState() => _MyChoresSectionState();
}

class _MyChoresSectionState extends ConsumerState<MyChoresSection> {
  /// Completed here and waiting for the realtime refresh.
  final Set<String> _done = {};

  Future<void> _complete(Chore chore) async {
    setState(() => _done.add(chore.id));
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(choresRepositoryProvider);
    try {
      await repo.setCompleted(chore.id, true);
      ref.invalidate(choresProvider);
      ref.invalidate(choreHistoryProvider);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('"${chore.title}" completed. Nice work!'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () async {
              try {
                await repo.setCompleted(chore.id, false);
              } on AppException catch (e) {
                messenger.showSnackBar(SnackBar(content: Text(e.message)));
              }
              if (mounted) setState(() => _done.remove(chore.id));
              ref.invalidate(choresProvider);
              ref.invalidate(choreHistoryProvider);
            },
          ),
        ));
    } on AppException catch (e) {
      if (mounted) setState(() => _done.remove(chore.id));
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final chores = ref
        .watch(myPendingChoresProvider)
        .where((c) => !_done.contains(c.id))
        .toList();
    if (chores.isEmpty) return const SizedBox.shrink();
    final shown = chores.take(5).toList();
    final now = DateTime.now();

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.cardSurface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.lightBorder),
          boxShadow: AppColors.cardShadow,
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.assignment_turned_in_outlined,
                    color: AppColors.primaryCoral, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Your chores (${chores.length})',
                    style: AppTypography.bodySemiBold,
                  ),
                ),
                TextButton(
                  onPressed: () => context.push('/chores'),
                  child: const Text('See all'),
                ),
              ],
            ),
            for (final c in shown)
              _ChoreRow(
                chore: c,
                overdue: c.isOverdue(now),
                onDone: () => _complete(c),
              ),
            if (chores.length > shown.length)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 4, 8, 4),
                child: Text(
                  '+${chores.length - shown.length} more in Chores',
                  style: AppTypography.caption,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ChoreRow extends StatelessWidget {
  const _ChoreRow({
    required this.chore,
    required this.overdue,
    required this.onDone,
  });

  final Chore chore;
  final bool overdue;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final color = overdue ? AppColors.error : AppColors.warning;
    final shared = chore.assignees.length > 1;
    return InkWell(
      onTap: () => context.push('/chores'),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 44,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(chore.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium),
                  if (chore.description != null &&
                      chore.description!.trim().isNotEmpty)
                    Text(chore.description!.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.caption),
                  const SizedBox(height: 2),
                  Text(
                    [
                      overdue ? 'Overdue' : 'Due',
                      choreDueLabel(chore),
                      if (shared) 'shared with ${chore.assignees.length - 1}',
                    ].join(' · '),
                    style: AppTypography.caption.copyWith(color: color),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Semantics(
              button: true,
              label: 'Mark ${chore.title} as done',
              child: OutlinedButton(
                onPressed: onDone,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.success,
                  side: const BorderSide(color: AppColors.success),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  minimumSize: const Size(0, 36),
                ),
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
