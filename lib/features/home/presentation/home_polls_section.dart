import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/poll.dart';
import '../../polls/data/polls_repository.dart';
import '../../polls/presentation/polls_providers.dart';
import '../../polls/presentation/polls_screen.dart' show PollCard;
import '../../../shared/models/member_permissions.dart';

/// Polls open for voting right now, soonest deadline first.
///
/// Built on [pollsProvider], so it inherits its guarantees: rows come
/// through RLS (only the member's own apartment, no drafts for members, no
/// polls from before they joined), the server closes expired polls on every
/// load, and Realtime plus an expiry timer keep the list current. A poll
/// leaves this list when it closes or expires; it stays in the database and
/// in Polls → Closed with its votes and results.
final homeOpenPollsProvider = Provider<AsyncValue<List<Poll>>>((ref) {
  return ref
      .watch(pollsProvider)
      .whenData((polls) => openPollsForHome(polls, ServerClock.now()));
});

/// Active, not yet expired polls (never drafts or closed ones), the one
/// closing soonest first; polls without a closing time come last.
List<Poll> openPollsForHome(List<Poll> polls, DateTime now) {
  return polls.where((p) => p.isOpen(now)).toList()
    ..sort((a, b) {
      final ae = a.expiresAt, be = b.expiresAt;
      if (ae == null && be == null) return b.createdAt.compareTo(a.createdAt);
      if (ae == null) return 1;
      if (be == null) return -1;
      return ae.compareTo(be);
    });
}

/// "Polls" at the bottom of Home.
class HomePollsSection extends ConsumerWidget {
  const HomePollsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final polls = ref.watch(homeOpenPollsProvider);
    final voted = ref.watch(myVotedPollsProvider).valueOrNull ?? const {};
    final canCreate = ref.watch(canDoProvider(MemberPermission.createPolls));

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Polls', style: AppTypography.sectionHeading),
              ),
              TextButton(
                onPressed: () => context.push('/polls'),
                child: const Text('See all'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          polls.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.primaryCoral),
                ),
              ),
            ),
            error: (_, __) => _EmptyPolls(
              text: 'Polls could not be loaded. Pull down to try again.',
              canCreate: false,
            ),
            data: (open) => open.isEmpty
                ? _EmptyPolls(
                    text: canCreate
                        ? 'No polls are open right now. Ask your roommates '
                            'something with a new poll.'
                        : 'No polls are open right now. New polls from your '
                            'admins will appear here.',
                    canCreate: canCreate,
                  )
                : Column(
                    children: [
                      for (final p in open)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: PollCard(poll: p, voted: voted.contains(p.id)),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _EmptyPolls extends StatelessWidget {
  const _EmptyPolls({required this.text, required this.canCreate});

  final String text;
  final bool canCreate;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.lightBorder),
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
            child: const Icon(Icons.how_to_vote_rounded,
                color: AppColors.primaryCoral),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('No active polls', style: AppTypography.bodySemiBold),
                const SizedBox(height: 2),
                Text(text, style: AppTypography.small),
                if (canCreate) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => context.push('/polls/new'),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Create poll'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
