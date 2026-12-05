import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/meeting.dart';
import '../../../shared/widgets/back_navigation.dart';
import '../../../shared/widgets/digital_time_picker.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../roommates/presentation/roommates_screen.dart';
import 'meeting_form_screen.dart';
import 'meetings_screen.dart';
import '../../../shared/models/member_permissions.dart';

class MeetingDetailScreen extends ConsumerStatefulWidget {
  const MeetingDetailScreen({super.key, required this.meetingId});
  final String meetingId;

  @override
  ConsumerState<MeetingDetailScreen> createState() => _MeetingDetailScreenState();
}

class _MeetingDetailScreenState extends ConsumerState<MeetingDetailScreen> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action, {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(meetingProvider(widget.meetingId));
      ref.invalidate(meetingsProvider);
      if (done != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
      }
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action, style: const TextStyle(color: AppColors.error)),
            ),
          ],
        ),
      ) ==
      true;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(meetingProvider(widget.meetingId));
    final me = ref.watch(currentUserIdProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final members = ref.watch(roommatesProvider).valueOrNull ?? const [];
    final profiles = memberProfiles(members);

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => context.canPop() ? context.pop() : context.go('/meetings'),
        ),
        title: Text('Meeting', style: AppTypography.sectionHeading),
      ),
      body: async.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: meetingErrorMessage(e),
          onRetry: () => ref.invalidate(meetingProvider(widget.meetingId)),
        ),
        data: (m) {
          if (m == null) {
            return const ElliMateEmptyState(
              icon: Icons.lock_outline_rounded,
              title: 'Meeting not available',
              subtitle: 'It may have been changed so that you are no longer invited.',
            );
          }
          final host = profiles[m.hostId];
          final canManage = m.canManage(me, isAdmin: isAdmin);
          final now = DateTime.now();
          final statusText = switch (m.status) {
            MeetingStatus.live => 'Live now · ${m.participantCount} in the call',
            MeetingStatus.scheduled => m.scheduledAt != null
                ? 'Scheduled for ${formatDateTime12(m.scheduledAt!.toLocal())}'
                : 'Scheduled',
            MeetingStatus.ended => 'Ended',
            MeetingStatus.cancelled => 'Cancelled',
          };

          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Row(
                children: [
                  Icon(m.isVideo ? Icons.videocam_rounded : Icons.call_rounded,
                      color: AppColors.primaryCoral),
                  const SizedBox(width: 8),
                  Text(m.isVideo ? 'Video meeting' : 'Voice meeting',
                      style: AppTypography.small),
                ],
              ),
              const SizedBox(height: 8),
              Text(m.title, style: AppTypography.screenHeading),
              const SizedBox(height: 6),
              Text(statusText,
                  style: AppTypography.bodySemiBold.copyWith(
                      color: m.isLive ? AppColors.success : AppColors.secondaryText)),
              if (m.description != null) ...[
                const SizedBox(height: 12),
                Text(m.description!, style: AppTypography.body),
              ],
              const SizedBox(height: 16),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: ElliMateAvatar(
                    imageUrl: host?.avatarUrl, name: host?.name ?? 'Host', radius: 18),
                title: Text(host?.name ?? 'Former roommate'),
                subtitle: const Text('Host'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.group_outlined),
                title: Text(m.audience == MeetingAudience.all
                    ? 'All roommates can join'
                    : 'Invited only'),
                subtitle: m.audience == MeetingAudience.invited
                    ? Text(m.invitees
                        .where((u) => u != m.hostId)
                        .map((u) => profiles[u]?.name ?? 'Roommate')
                        .join(', '))
                    : null,
              ),
              if (m.startedAt != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.schedule_rounded),
                  title: Text('Started ${formatDateTime12(m.startedAt!.toLocal())}'),
                  subtitle: m.endedAt != null
                      ? Text('Ended ${formatDateTime12(m.endedAt!.toLocal())}')
                      : null,
                ),
              if (m.attendees.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(m.isLive ? 'In the call' : 'Attended', style: AppTypography.labelText),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final u in m.isLive
                        ? m.attendance.where((a) => a.isPresent).map((a) => a.userId).whereType<String>().toSet()
                        : m.attendees)
                      Chip(
                        avatar: ElliMateAvatar(
                            imageUrl: profiles[u]?.avatarUrl,
                            name: profiles[u]?.name ?? '?',
                            radius: 12),
                        label: Text(profiles[u]?.name ?? 'Roommate'),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 28),
              if (m.isLive)
                ElliMateButton(
                  label: 'Join meeting',
                  icon: m.isVideo ? Icons.videocam_rounded : Icons.call_rounded,
                  onPressed: () => context.push('/meetings/${m.id}/room'),
                ),
              if (m.canStart(me, now) &&
                  ref.watch(canDoProvider(MemberPermission.startCalls))) ...[
                ElliMateButton(
                  label: 'Start meeting',
                  isLoading: _busy,
                  onPressed: () => _run(() async {
                    await ref.read(meetingsRepositoryProvider).start(m.id);
                    if (context.mounted) await context.push('/meetings/${m.id}/room');
                  }),
                ),
              ] else if (m.isScheduled && m.isHost(me))
                Text('You can start it up to 15 minutes before its time.',
                    style: AppTypography.caption, textAlign: TextAlign.center),
              if (m.isScheduled && !m.isHost(me))
                Text('You can join once the host starts it. You will be notified.',
                    style: AppTypography.caption, textAlign: TextAlign.center),
              if (canManage && m.isScheduled) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => context.push('/meetings/${m.id}/edit', extra: m),
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Edit meeting'),
                ),
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          if (await _confirm('Cancel this meeting?',
                              'Everyone invited is told it will not take place.', 'Cancel meeting')) {
                            await _run(() => ref.read(meetingsRepositoryProvider).cancel(m.id),
                                done: 'Meeting cancelled.');
                          }
                        },
                  icon: const Icon(Icons.event_busy_rounded, color: AppColors.error),
                  label: const Text('Cancel meeting', style: TextStyle(color: AppColors.error)),
                ),
              ],
              if (canManage && m.isLive) ...[
                const SizedBox(height: 12),
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          if (await _confirm('End for everyone?',
                              'Everyone in the call is disconnected.', 'End meeting')) {
                            await _run(
                                () => ref.read(meetingsRepositoryProvider).endForEveryone(m.id),
                                done: 'Meeting ended.');
                          }
                        },
                  icon: const Icon(Icons.call_end_rounded, color: AppColors.error),
                  label: const Text('End meeting for everyone',
                      style: TextStyle(color: AppColors.error)),
                ),
              ],
              if (!m.isOver) const SizedBox(height: 8) else const SizedBox.shrink(),
            ],
          );
        },
      ),
    );
  }
}

/// Wraps the edit form with the meeting loaded (deep links have no extra).
class MeetingEditLoader extends ConsumerWidget {
  const MeetingEditLoader({super.key, required this.meetingId, this.initial});
  final String meetingId;
  final Meeting? initial;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (initial != null) return _form(initial!);
    final async = ref.watch(meetingProvider(meetingId));
    return async.when(
      loading: () => const Scaffold(body: ElliMateLoading()),
      error: (e, _) => Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close_rounded),
            tooltip: 'Close',
            onPressed: () => goBackOrHome(context),
          ),
        ),
        body: ElliMateErrorState(message: meetingErrorMessage(e)),
      ),
      data: (m) => m == null
          ? const Scaffold(body: ElliMateEmptyState(icon: Icons.lock_outline_rounded, title: 'Meeting not available'))
          : _form(m),
    );
  }

  Widget _form(Meeting m) => MeetingFormScreen(existing: m);
}
