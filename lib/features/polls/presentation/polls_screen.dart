import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/poll.dart';
import '../../../shared/widgets/digital_time_picker.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../data/polls_repository.dart';
import 'polls_providers.dart';
import '../../../shared/models/member_permissions.dart';

/// Active, closed and (for admins) draft polls of the apartment.
class PollsScreen extends ConsumerWidget {
  const PollsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Admins, or members when an admin allows it (drafts: their own).
    final canCreate = ref.watch(canDoProvider(MemberPermission.createPolls));
    final pollsAsync = ref.watch(pollsProvider);
    final voted = ref.watch(myVotedPollsProvider).valueOrNull ?? const {};

    final tabs = <String>['Open', 'Closed', if (canCreate) 'Drafts'];

    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        backgroundColor: AppColors.creamBackground,
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_rounded),
            tooltip: 'Back',
            onPressed: () =>
                context.canPop() ? context.pop() : context.go('/home'),
          ),
          title: Text('Polls', style: AppTypography.sectionHeading),
          bottom: TabBar(
            labelColor: AppColors.primaryCoral,
            unselectedLabelColor: AppColors.secondaryText,
            indicatorColor: AppColors.primaryCoral,
            tabs: [for (final t in tabs) Tab(text: t)],
          ),
        ),
        floatingActionButton: canCreate
            ? FloatingActionButton.extended(
                heroTag: 'new-poll',
                onPressed: () => context.push('/polls/new'),
                backgroundColor: AppColors.primaryCoral,
                foregroundColor: AppColors.white,
                icon: const Icon(Icons.add_rounded),
                label: const Text('New poll'),
              )
            : null,
        body: pollsAsync.when(
          loading: () => const ElliMateLoading(),
          error: (e, _) => ElliMateErrorState(
            message: friendlyError(e),
            onRetry: () => ref.read(pollsProvider.notifier).refresh(),
          ),
          data: (polls) {
            final now = ServerClock.now();
            final open = polls.where((p) => p.isOpen(now)).toList();
            final closed = polls.where((p) => p.isClosed(now)).toList()
              ..sort((a, b) => (b.closedAt ?? b.expiresAt ?? b.updatedAt)
                  .compareTo(a.closedAt ?? a.expiresAt ?? a.updatedAt));
            final drafts =
                polls.where((p) => p.status == PollStatus.draft).toList();

            Widget list(List<Poll> items, String emptyTitle, String emptyText) {
              return RefreshIndicator(
                color: AppColors.primaryCoral,
                onRefresh: () => ref.read(pollsProvider.notifier).refresh(),
                child: items.isEmpty
                    ? ListView(
                        children: [
                          const SizedBox(height: 80),
                          ElliMateEmptyState(
                            icon: Icons.how_to_vote_outlined,
                            title: emptyTitle,
                            subtitle: emptyText,
                          ),
                        ],
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 12),
                        itemBuilder: (_, i) => PollCard(
                          poll: items[i],
                          voted: voted.contains(items[i].id),
                        ),
                      ),
              );
            }

            return TabBarView(
              children: [
                list(
                  open,
                  'No open polls',
                  canCreate
                      ? 'Create a poll to let your roommates vote.'
                      : 'When an admin opens a poll, it appears here.',
                ),
                list(closed, 'No closed polls',
                    'Finished polls and their results appear here.'),
                if (canCreate)
                  list(drafts, 'No drafts',
                      'Save a poll as a draft to publish it later.'),
              ],
            );
          },
        ),
      ),
    );
  }
}

class PollCard extends StatelessWidget {
  const PollCard({super.key, required this.poll, this.voted = false});

  final Poll poll;
  final bool voted;

  @override
  Widget build(BuildContext context) {
    final now = ServerClock.now();
    final closed = poll.isClosed(now);
    final String when;
    if (poll.status == PollStatus.draft) {
      when = 'Draft · not visible to members';
    } else if (closed) {
      final t = poll.closedAt ?? poll.expiresAt;
      when = t == null ? 'Closed' : 'Closed ${formatDateTime12(t)}';
    } else if (poll.expiresAt != null) {
      when = 'Closes ${formatDateTime12(poll.expiresAt!)}';
    } else {
      when = 'Open until an admin closes it';
    }

    return ElliMateCard(
      onTap: () => context.push('/polls/${poll.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(poll.categoryIcon, size: 16, color: AppColors.blue),
              const SizedBox(width: 6),
              Expanded(
                child: Text(poll.categoryLabel,
                    style:
                        AppTypography.caption.copyWith(color: AppColors.blue)),
              ),
              _StatusChip(poll: poll, closed: closed),
            ],
          ),
          const SizedBox(height: 8),
          Text(poll.title, style: AppTypography.bodySemiBold),
          const SizedBox(height: 6),
          Text(when, style: AppTypography.small),
          const SizedBox(height: 8),
          Row(
            children: [
              const Icon(Icons.people_alt_outlined,
                  size: 16, color: AppColors.secondaryText),
              const SizedBox(width: 4),
              Text(
                '${poll.totalVotes} ${poll.totalVotes == 1 ? 'vote' : 'votes'}',
                style: AppTypography.caption,
              ),
              if (poll.isAnonymous) ...[
                const SizedBox(width: 12),
                const Icon(Icons.visibility_off_outlined,
                    size: 16, color: AppColors.secondaryText),
                const SizedBox(width: 4),
                Text('Anonymous', style: AppTypography.caption),
              ],
              const Spacer(),
              if (voted)
                Row(
                  children: [
                    const Icon(Icons.check_circle_rounded,
                        size: 16, color: AppColors.success),
                    const SizedBox(width: 4),
                    Text('You voted',
                        style: AppTypography.caption
                            .copyWith(color: AppColors.success)),
                  ],
                )
              else if (poll.isOpen(now))
                Text('Vote now',
                    style: AppTypography.caption.copyWith(
                        color: AppColors.primaryCoral,
                        fontWeight: FontWeight.w700)),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.poll, required this.closed});
  final Poll poll;
  final bool closed;

  @override
  Widget build(BuildContext context) {
    final (label, color) = poll.status == PollStatus.draft
        ? ('Draft', AppColors.secondaryText)
        : closed
            ? ('Closed', AppColors.primaryNavy)
            : ('Open', AppColors.success);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(label,
          style: AppTypography.caption
              .copyWith(color: color, fontWeight: FontWeight.w700)),
    );
  }
}
