import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/poll.dart';
import '../../../shared/widgets/digital_time_picker.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../data/polls_repository.dart';
import 'polls_providers.dart';
import '../../../shared/models/member_permissions.dart';

class PollDetailScreen extends ConsumerStatefulWidget {
  const PollDetailScreen({super.key, required this.pollId});
  final String pollId;

  @override
  ConsumerState<PollDetailScreen> createState() => _PollDetailScreenState();
}

class _PollDetailScreenState extends ConsumerState<PollDetailScreen> {
  String? _voting; // option being saved
  bool _busy = false;

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _vote(Poll poll, PollResults results, PollOptionResult o) async {
    if (_voting != null || results.myOptionId == o.id) return;
    if (!poll.allowVoteChange) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Vote for this option?'),
          content: Text(
              '"${o.label}"\n\nThis poll does not allow changing your vote later.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Vote')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _voting = o.id);
    try {
      await ref.read(pollsRepositoryProvider).vote(poll.id, o.id);
      ref.invalidate(pollResultsProvider(poll.id));
      ref.invalidate(myVotedPollsProvider);
      _snack(results.hasVoted ? 'Vote changed.' : 'Vote saved.');
    } on AppException catch (e) {
      _snack(e.message);
      ref.read(pollsProvider.notifier).refresh();
    } finally {
      if (mounted) setState(() => _voting = null);
    }
  }

  Future<void> _admin(Poll poll, String action) async {
    final repo = ref.read(pollsRepositoryProvider);
    if (action == 'edit') {
      context.push('/polls/${poll.id}/edit');
      return;
    }
    final (title, body, confirm) = switch (action) {
      'open' => (
          'Publish this poll?',
          'All members will be notified and can start voting.',
          'Publish'
        ),
      'reopen' => (
          'Reopen voting?',
          'Members can vote again until the poll closes.',
          'Reopen'
        ),
      'close' => (
          'Close this poll now?',
          'Voting ends for everyone and the results become visible.',
          'Close poll'
        ),
      _ => (
          'Delete this poll?',
          'The poll, its votes and its notifications are removed for everyone. This cannot be undone.',
          'Delete'
        ),
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirm,
                style: TextStyle(
                    color: action == 'delete' || action == 'close'
                        ? AppColors.error
                        : AppColors.primaryCoral)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      switch (action) {
        case 'open':
        case 'reopen':
          await repo.setStatus(poll.id, PollStatus.active);
        case 'close':
          await repo.setStatus(poll.id, PollStatus.closed);
        case 'delete':
          await repo.deletePoll(poll.id);
          await ref.read(pollsProvider.notifier).refresh();
          if (mounted) {
            context.canPop() ? context.pop() : context.go('/polls');
          }
          return;
      }
      await ref.read(pollsProvider.notifier).refresh();
      ref.invalidate(pollResultsProvider(poll.id));
    } on AppException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pollAsync = ref.watch(pollProvider(widget.pollId));
    final resultsAsync = ref.watch(pollResultsProvider(widget.pollId));
    // Admins, or the member who created it while members may create polls.
    final canManage = ref.canChange(
        MemberPermission.createPolls, pollAsync.valueOrNull?.createdBy);

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/polls'),
        ),
        title: Text('Poll', style: AppTypography.sectionHeading),
        actions: [
          if (canManage && pollAsync.valueOrNull != null)
            _AdminMenu(
              poll: pollAsync.value!,
              busy: _busy,
              onSelected: (a) => _admin(pollAsync.value!, a),
            ),
        ],
      ),
      body: pollAsync.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: friendlyError(e),
          onRetry: () => ref.invalidate(pollProvider(widget.pollId)),
        ),
        data: (poll) {
          final now = ServerClock.now();
          final open = poll.isOpen(now);
          final closed = poll.isClosed(now);
          return RefreshIndicator(
            color: AppColors.primaryCoral,
            onRefresh: () async {
              await ref.read(pollsProvider.notifier).refresh();
              ref.invalidate(pollResultsProvider(poll.id));
            },
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Row(
                  children: [
                    Icon(poll.categoryIcon, size: 18, color: AppColors.blue),
                    const SizedBox(width: 6),
                    Text(poll.categoryLabel,
                        style: AppTypography.small
                            .copyWith(color: AppColors.blue)),
                  ],
                ),
                const SizedBox(height: 8),
                Text(poll.title, style: AppTypography.screenHeading),
                if (poll.description != null &&
                    poll.description!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(poll.description!,
                      style: AppTypography.body
                          .copyWith(color: AppColors.secondaryText)),
                ],
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _Chip(
                      icon: poll.status == PollStatus.draft
                          ? Icons.edit_note_rounded
                          : closed
                              ? Icons.lock_outline_rounded
                              : Icons.how_to_vote_outlined,
                      text: poll.status == PollStatus.draft
                          ? 'Draft (only admins see it)'
                          : closed
                              ? 'Closed${(poll.closedAt ?? poll.expiresAt) != null ? ' ${formatDateTime12(poll.closedAt ?? poll.expiresAt!)}' : ''}'
                              : poll.expiresAt != null
                                  ? 'Closes ${formatDateTime12(poll.expiresAt!)}'
                                  : 'Open',
                    ),
                    _Chip(
                      icon: poll.isAnonymous
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      text: poll.isAnonymous
                          ? 'Anonymous voting'
                          : 'Public voting (names shown)',
                    ),
                    _Chip(
                      icon: poll.allowVoteChange
                          ? Icons.swap_horiz_rounded
                          : Icons.lock_clock_outlined,
                      text: poll.allowVoteChange
                          ? 'You can change your vote'
                          : 'Votes are final',
                    ),
                    _Chip(
                      icon: Icons.bar_chart_rounded,
                      text:
                          'Results: ${poll.resultsVisibility.label.toLowerCase()}',
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                resultsAsync.when(
                  loading: () => const Padding(
                    padding: EdgeInsets.all(32),
                    child: ElliMateLoading(),
                  ),
                  error: (e, _) => ElliMateErrorState(
                    message: friendlyError(e),
                    onRetry: () => ref.invalidate(pollResultsProvider(poll.id)),
                  ),
                  data: (r) => _Options(
                    poll: poll,
                    results: r,
                    canVote: open && (!r.hasVoted || poll.allowVoteChange),
                    voting: _voting,
                    onVote: (o) => _vote(poll, r, o),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Options extends StatelessWidget {
  const _Options({
    required this.poll,
    required this.results,
    required this.canVote,
    required this.voting,
    required this.onVote,
  });

  final Poll poll;
  final PollResults results;
  final bool canVote;
  final String? voting;
  final void Function(PollOptionResult) onVote;

  @override
  Widget build(BuildContext context) {
    final leaders = results.leaders;
    final closed = poll.isClosed(ServerClock.now());
    String hint;
    if (poll.status == PollStatus.draft) {
      hint = 'Publish the poll to let members vote.';
    } else if (closed) {
      hint = results.hasVoted
          ? 'Voting has ended. Your vote is marked.'
          : 'Voting has ended.';
    } else if (!results.hasVoted) {
      hint = 'Tap an option to vote.';
    } else if (poll.allowVoteChange) {
      hint = 'You voted. Tap another option to change your vote.';
    } else {
      hint = 'You voted. Votes in this poll are final.';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(hint, style: AppTypography.small),
        const SizedBox(height: 12),
        for (final o in results.options) ...[
          _OptionTile(
            option: o,
            results: results,
            mine: results.myOptionId == o.id,
            leader: closed && leaders.contains(o.id),
            enabled: canVote && voting == null,
            saving: voting == o.id,
            onTap: () => onVote(o),
          ),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 4),
        Text(
          results.resultsVisible
              ? '${results.totalVotes} ${results.totalVotes == 1 ? 'vote' : 'votes'} in total'
              : switch (poll.resultsVisibility) {
                  ResultsVisibility.afterVote =>
                    'Results appear after you vote · ${results.totalVotes} ${results.totalVotes == 1 ? 'vote' : 'votes'} so far',
                  _ =>
                    'Results appear when the poll closes · ${results.totalVotes} ${results.totalVotes == 1 ? 'vote' : 'votes'} so far',
                },
          style: AppTypography.caption,
        ),
      ],
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.option,
    required this.results,
    required this.mine,
    required this.leader,
    required this.enabled,
    required this.saving,
    required this.onTap,
  });

  final PollOptionResult option;
  final PollResults results;
  final bool mine;
  final bool leader;
  final bool enabled;
  final bool saving;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final share = results.share(option);
    final visible = results.resultsVisible;
    return Semantics(
      button: enabled,
      selected: mine,
      label: '${option.label}${mine ? ', your vote' : ''}'
          '${visible ? ', ${option.votes ?? 0} votes' : ''}',
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.cardSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: mine ? AppColors.primaryCoral : AppColors.lightBorder,
              width: mine ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              if (visible)
                Positioned.fill(
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: share,
                    child: Container(
                      color: (mine ? AppColors.primaryCoral : AppColors.blue)
                          .withValues(alpha: 0.12),
                    ),
                  ),
                ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (saving)
                          const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: AppColors.primaryCoral),
                          )
                        else
                          Icon(
                            mine
                                ? Icons.radio_button_checked_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: mine
                                ? AppColors.primaryCoral
                                : AppColors.secondaryText,
                            size: 20,
                          ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(option.label,
                              style: AppTypography.bodyMedium),
                        ),
                        if (leader)
                          const Padding(
                            padding: EdgeInsets.only(right: 6),
                            child: Icon(Icons.emoji_events_rounded,
                                color: AppColors.warning, size: 18),
                          ),
                        if (visible)
                          Text(
                            '${(share * 100).round()}% · ${option.votes ?? 0}',
                            style: AppTypography.smallMedium,
                          ),
                      ],
                    ),
                    if (visible &&
                        option.voters != null &&
                        option.voters!.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final v in option.voters!)
                            Tooltip(
                              message: v.name,
                              child: ElliMateAvatar(
                                imageUrl: v.avatarUrl,
                                name: v.name,
                                radius: 12,
                                userId: v.userId,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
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
  const _Chip({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.lightBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: AppColors.primaryNavy),
          const SizedBox(width: 6),
          Flexible(child: Text(text, style: AppTypography.caption)),
        ],
      ),
    );
  }
}

class _AdminMenu extends StatelessWidget {
  const _AdminMenu({
    required this.poll,
    required this.busy,
    required this.onSelected,
  });

  final Poll poll;
  final bool busy;
  final void Function(String) onSelected;

  @override
  Widget build(BuildContext context) {
    final now = ServerClock.now();
    final closed = poll.isClosed(now);
    final canReopen = poll.status == PollStatus.closed &&
        (poll.expiresAt == null || poll.expiresAt!.isAfter(now));
    if (busy) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
              strokeWidth: 2, color: AppColors.primaryCoral),
        ),
      );
    }
    return PopupMenuButton<String>(
      tooltip: 'Poll options',
      onSelected: onSelected,
      itemBuilder: (_) => [
        if (!closed)
          const PopupMenuItem(value: 'edit', child: Text('Edit poll')),
        if (poll.status == PollStatus.draft)
          const PopupMenuItem(value: 'open', child: Text('Publish now')),
        if (poll.isOpen(now))
          const PopupMenuItem(value: 'close', child: Text('Close voting')),
        if (canReopen)
          const PopupMenuItem(value: 'reopen', child: Text('Reopen voting')),
        const PopupMenuItem(
          value: 'delete',
          child: Text('Delete poll', style: TextStyle(color: AppColors.error)),
        ),
      ],
    );
  }
}
