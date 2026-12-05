import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/models/meeting.dart';
import '../../../shared/widgets/digital_time_picker.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../roommates/presentation/roommates_screen.dart';
import '../../../shared/models/member_permissions.dart';

/// Meetings of the current apartment that the user may join (RLS).
final meetingsProvider = FutureProvider.autoDispose<List<Meeting>>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return [];
  ref.watch(_meetingsRealtimeProvider);
  return ref.read(meetingsRepositoryProvider).fetchMeetings(apartment.id);
});

final meetingProvider =
    FutureProvider.autoDispose.family<Meeting?, String>((ref, id) async {
  ref.watch(_meetingsRealtimeProvider);
  return ref.read(meetingsRepositoryProvider).fetchMeeting(id);
});

/// Bumps whenever a meeting, its invitations or its attendance change, so
/// statuses and participant counts update live.
final _meetingsRealtimeProvider = StateProvider.autoDispose<int>((ref) {
  final client = ref.watch(supabaseClientProvider);
  final apartmentId =
      ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  if (apartmentId == null) return 0;
  Timer? debounce;
  void bump() {
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 300), () {
      ref.controller.state++;
    });
  }

  final channel = client
      .channel('meetings:$apartmentId:${DateTime.now().microsecondsSinceEpoch}')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'meetings',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'apartment_id',
          value: apartmentId,
        ),
        callback: (_) => bump(),
      )
      // Attendance and invitations carry no apartment id; RLS limits the
      // events to meetings this user can see.
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'meeting_participants',
        callback: (_) => bump(),
      )
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'meeting_invitees',
        callback: (_) => bump(),
      )
      .subscribe();
  ref.onDispose(() {
    debounce?.cancel();
    client.removeChannel(channel);
  });
  return 0;
});

/// Names and photos of the apartment's members, for hosts and attendees.
Map<String, UserProfileSummary> memberProfiles(List<ApartmentMember> members) =>
    {
      for (final m in members)
        if (m.profile != null) m.userId: m.profile!
    };

class MeetingsScreen extends ConsumerWidget {
  const MeetingsScreen({super.key});

  void _newMeeting(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading:
                  const Icon(Icons.bolt_rounded, color: AppColors.primaryCoral),
              title: const Text('Start a meeting now'),
              subtitle: const Text('Roommates are told it has started'),
              onTap: () {
                Navigator.pop(ctx);
                context.push('/meetings/new?instant=1');
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.event_rounded, color: AppColors.primaryNavy),
              title: const Text('Schedule a meeting'),
              subtitle: const Text('Pick a date and time'),
              onTap: () {
                Navigator.pop(ctx);
                context.push('/meetings/new');
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(meetingsProvider);
    // Admins, or members while an admin lets members start calls.
    final canStart = ref.watch(canDoProvider(MemberPermission.startCalls));
    final profiles =
        memberProfiles(ref.watch(roommatesProvider).valueOrNull ?? const []);

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Text('Meetings', style: AppTypography.sectionHeading),
      ),
      floatingActionButton: !canStart
          ? null
          : FloatingActionButton.extended(
              heroTag: 'new-meeting',
              backgroundColor: AppColors.primaryCoral,
              foregroundColor: AppColors.white,
              onPressed: () => _newMeeting(context),
              icon: const Icon(Icons.add_rounded),
              label: const Text('New meeting'),
            ),
      body: async.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: meetingErrorMessage(e),
          onRetry: () => ref.invalidate(meetingsProvider),
        ),
        data: (meetings) {
          final s = groupMeetings(meetings);
          if (s.isEmpty) {
            return ElliMateEmptyState(
              icon: Icons.groups_rounded,
              title: 'No meetings yet',
              subtitle: 'Hold a voice or video meeting with your roommates, '
                  'now or at a set time.',
              actionLabel: canStart ? 'New meeting' : null,
              onAction: canStart ? () => _newMeeting(context) : null,
            );
          }
          return RefreshIndicator(
            color: AppColors.primaryCoral,
            onRefresh: () async => ref.invalidate(meetingsProvider),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                if (s.live.isNotEmpty) ...[
                  const _Heading('Live now'),
                  for (final m in s.live)
                    MeetingCard(meeting: m, profiles: profiles),
                ],
                if (s.upcoming.isNotEmpty) ...[
                  const _Heading('Upcoming'),
                  for (final m in s.upcoming)
                    MeetingCard(meeting: m, profiles: profiles),
                ],
                if (s.past.isNotEmpty) ...[
                  const _Heading('Past'),
                  for (final m in s.past.take(30))
                    MeetingCard(meeting: m, profiles: profiles),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
        child: Semantics(
          header: true,
          child: Text(text,
              style: AppTypography.small.copyWith(
                color: AppColors.secondaryText,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
              )),
        ),
      );
}

class MeetingCard extends StatelessWidget {
  const MeetingCard({super.key, required this.meeting, required this.profiles});
  final Meeting meeting;
  final Map<String, UserProfileSummary> profiles;

  @override
  Widget build(BuildContext context) {
    final m = meeting;
    final host = profiles[m.hostId];
    final status = switch (m.status) {
      MeetingStatus.live => '● Live · ${m.participantCount} in the call',
      MeetingStatus.scheduled => m.scheduledAt != null
          ? formatDateTime12(m.scheduledAt!.toLocal())
          : 'Scheduled',
      MeetingStatus.ended => 'Ended'
          '${m.endedAt != null ? ' · ${formatDateTime12(m.endedAt!.toLocal())}' : ''}',
      MeetingStatus.cancelled => 'Cancelled',
    };
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      color: AppColors.cardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
            color: m.isLive ? AppColors.success : AppColors.lightBorder,
            width: m.isLive ? 1.5 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => context.push('/meetings/${m.id}'),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: (m.isLive ? AppColors.success : AppColors.primaryCoral)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  m.isVideo ? Icons.videocam_rounded : Icons.call_rounded,
                  color: m.isLive ? AppColors.success : AppColors.primaryCoral,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(m.title,
                        style: AppTypography.bodySemiBold,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text(
                      '${m.isVideo ? 'Video' : 'Voice'} · '
                      'Host: ${host?.name ?? 'Roommate'}'
                      '${m.audience == MeetingAudience.invited ? ' · Invited only' : ''}',
                      style: AppTypography.small,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(status,
                        style: AppTypography.caption.copyWith(
                          color: m.isLive
                              ? AppColors.success
                              : AppColors.secondaryText,
                          fontWeight: m.isLive ? FontWeight.w600 : null,
                        )),
                  ],
                ),
              ),
              if (m.isLive)
                FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: AppColors.success),
                  onPressed: () => context.push('/meetings/${m.id}/room'),
                  child: const Text('Join'),
                )
              else if (host != null)
                ElliMateAvatar(
                    imageUrl: host.avatarUrl, name: host.name, radius: 16),
            ],
          ),
        ),
      ),
    );
  }
}
