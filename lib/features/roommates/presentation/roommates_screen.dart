import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../apartment/presentation/invite_share.dart';
import '../../../shared/models/member_permissions.dart';

final roommatesProvider = FutureProvider<List<ApartmentMember>>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return [];
  return ref.read(apartmentRepositoryProvider).fetchMembers(apartment.id);
});

class RoommatesScreen extends ConsumerWidget {
  const RoommatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final membersAsync = ref.watch(roommatesProvider);
    final apartment = ref.watch(currentApartmentProvider).valueOrNull;
    final invite = ref.watch(inviteInfoProvider).valueOrNull;

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/home'),
        ),
        title: Text('Roommates', style: AppTypography.sectionHeading),
      ),
      body: membersAsync.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: 'Unable to load roommates.',
          onRetry: () => ref.invalidate(roommatesProvider),
        ),
        data: (members) => RefreshIndicator(
          color: AppColors.primaryCoral,
          onRefresh: () async => ref.invalidate(roommatesProvider),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              for (final m in members) ...[
                _RoommateCard(member: m, apartment: apartment),
                const SizedBox(height: 10),
              ],
              // Admins, and members when an admin allows it (server-side)
              if (apartment != null &&
                  invite != null &&
                  invite.active &&
                  invite.code != null) ...[
                const SizedBox(height: 12),
                _InviteHint(
                  apartmentName: apartment.name,
                  inviteCode: invite.code!,
                  alone: members.length <= 1,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _InviteHint extends StatelessWidget {
  const _InviteHint({
    required this.apartmentName,
    required this.inviteCode,
    required this.alone,
  });
  final String apartmentName;
  final String inviteCode;
  final bool alone;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.lightCoral.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(alone ? "You're the only one here" : 'Invite a roommate',
              style: AppTypography.bodySemiBold),
          const SizedBox(height: 4),
          Text(
            'Share the invitation so roommates can join.',
            style: AppTypography.small,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text(
                inviteCode,
                style: AppTypography.sectionHeading.copyWith(letterSpacing: 4),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Copy invitation code',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: inviteCode));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Invitation code copied!')),
                  );
                },
                icon: const Icon(Icons.copy_rounded, size: 20),
              ),
              Builder(
                builder: (btnContext) => TextButton.icon(
                  onPressed: () => shareInvite(btnContext,
                      apartmentName: apartmentName, code: inviteCode),
                  icon: const Icon(Icons.share_rounded, size: 18),
                  label: const Text('Share'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RoommateCard extends ConsumerWidget {
  const _RoommateCard({required this.member, required this.apartment});
  final ApartmentMember member;
  final Apartment? apartment;

  Future<bool> _confirm(
      BuildContext context, String title, String body, String action,
      {bool danger = false}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action,
                style: danger ? const TextStyle(color: AppColors.error) : null),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _run(BuildContext context, WidgetRef ref,
      Future<void> Function() action, String done) async {
    try {
      await action();
      ref.invalidate(roommatesProvider);
      ref.invalidate(currentMembershipProvider);
      ref.invalidate(currentApartmentProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(done)));
      }
    } on AppException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _setRole(BuildContext context, WidgetRef ref, bool admin) async {
    final name = member.profile?.name ?? 'this roommate';
    final ok = await _confirm(
      context,
      admin ? 'Make $name an admin?' : 'Remove admin role from $name?',
      admin
          ? 'Admins can post updates, manage chores, expenses, polls, the invitation code and members (but not you, the main admin, or other admins).'
          : '$name will become a regular member.',
      admin ? 'Make admin' : 'Remove admin',
    );
    if (!ok || !context.mounted) return;
    await _run(
      context,
      ref,
      () => ref.read(apartmentRepositoryProvider).setMemberRole(
            apartmentId: member.apartmentId,
            userId: member.userId,
            admin: admin,
          ),
      admin ? '$name is now an admin.' : '$name is now a regular member.',
    );
  }

  Future<void> _transfer(BuildContext context, WidgetRef ref) async {
    final name = member.profile?.name ?? 'this roommate';
    final ok = await _confirm(
      context,
      'Make $name the main admin?',
      '$name will manage admins, ownership and everything you manage now. '
          'You stay an admin, but only $name can change roles afterwards. '
          'This cannot be undone by you.',
      'Transfer',
      danger: true,
    );
    if (!ok || !context.mounted) return;
    await _run(
      context,
      ref,
      () => ref.read(apartmentRepositoryProvider).transferOwnership(
            apartmentId: member.apartmentId,
            newOwnerId: member.userId,
          ),
      '$name is now the main admin.',
    );
  }

  Future<void> _confirmRemove(BuildContext context, WidgetRef ref) async {
    final name = member.profile?.name ?? 'this roommate';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove $name?'),
        content: const Text(
          'They will lose access to the apartment chat, laundry and updates. '
          'Their upcoming laundry bookings will be cancelled.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child:
                const Text('Remove', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await ref.read(apartmentRepositoryProvider).removeMember(
            apartmentId: member.apartmentId,
            userId: member.userId,
          );
      ref.invalidate(roommatesProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$name was removed.')),
        );
      }
    } on AppException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(currentUserIdProvider);
    final isMe = me == member.userId;
    final iAmAdmin = ref.watch(isAdminProvider);
    final iAmOwner = apartment?.isOwner(me) ?? false;
    final name = member.profile?.name ?? 'Unknown';
    final isAdmin = member.role == 'admin';
    final isOwner = apartment?.isOwner(member.userId) ?? false;
    final role = isOwner ? 'Main admin' : (isAdmin ? 'Admin' : 'Member');

    void openProfile() => context.push('/roommates/${member.userId}');

    // Main admin: everything. Other admins: only regular members.
    final canRemove = !isMe && !isOwner && (iAmOwner || (iAmAdmin && !isAdmin));
    // Roles: the main admin, or anyone while an admin lets members manage
    // roles (never their own role or the main admin's).
    final rolesOpen = (ref.watch(memberPermissionsProvider).valueOrNull ??
            MemberPermissions.defaults)
        .allows(MemberPermission.manageRoles);
    final canChangeRole = (iAmOwner || rolesOpen) && !isMe && !isOwner;
    final hasMenu = canRemove || canChangeRole;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        // All apartment members can open a roommate's profile
        onTap: openProfile,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.cardSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.lightBorder),
            boxShadow: AppColors.cardShadow,
          ),
          child: Row(
            children: [
              ElliMateAvatar(
                imageUrl: member.profile?.avatarUrl,
                name: name,
                radius: 24,
                userId: member.userId,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(isMe ? '$name (You)' : name,
                        style: AppTypography.bodySemiBold),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: isAdmin || isOwner
                                ? AppColors.primaryCoral.withValues(alpha: 0.12)
                                : AppColors.lightBorder,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            role,
                            style: AppTypography.caption.copyWith(
                              color: isAdmin || isOwner
                                  ? AppColors.primaryCoral
                                  : AppColors.secondaryText,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (hasMenu)
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert_rounded,
                      color: AppColors.secondaryText),
                  tooltip: 'Roommate options',
                  onSelected: (value) {
                    if (value == 'profile') openProfile();
                    if (value == 'promote') _setRole(context, ref, true);
                    if (value == 'demote') _setRole(context, ref, false);
                    if (value == 'transfer') _transfer(context, ref);
                    if (value == 'remove') _confirmRemove(context, ref);
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'profile',
                      child: Text('View profile'),
                    ),
                    if (canChangeRole && !isAdmin)
                      const PopupMenuItem(
                        value: 'promote',
                        child: Text('Make admin'),
                      ),
                    if (canChangeRole && isAdmin)
                      const PopupMenuItem(
                        value: 'demote',
                        child: Text('Remove admin role'),
                      ),
                    if (iAmOwner && canChangeRole)
                      const PopupMenuItem(
                        value: 'transfer',
                        child: Text('Make main admin'),
                      ),
                    if (canRemove)
                      const PopupMenuItem(
                        value: 'remove',
                        child: Text('Remove from apartment'),
                      ),
                  ],
                ),
              if (!hasMenu)
                IconButton(
                  tooltip: 'View profile',
                  onPressed: openProfile,
                  icon: const Icon(Icons.chevron_right_rounded,
                      color: AppColors.secondaryText),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
