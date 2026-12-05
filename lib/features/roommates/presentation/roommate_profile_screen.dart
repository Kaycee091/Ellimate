import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/roommate_profile.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_states.dart';

final roommateProfileProvider = FutureProvider.autoDispose
    .family<RoommateProfile, String>((ref, userId) async {
  // Reload if the viewer changes apartment or account.
  ref.watch(currentUserIdProvider);
  final apartment = await ref.watch(currentApartmentProvider.future);
  return ref
      .read(apartmentRepositoryProvider)
      .fetchRoommateProfile(userId, apartmentId: apartment?.id);
});

/// Read-only profile of a roommate within the current apartment.
class RoommateProfileScreen extends ConsumerWidget {
  const RoommateProfileScreen({super.key, required this.userId});
  final String userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileAsync = ref.watch(roommateProfileProvider(userId));

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/roommates'),
        ),
        title: Text('Roommate Profile', style: AppTypography.sectionHeading),
      ),
      body: profileAsync.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: friendlyError(e),
          onRetry: () => ref.invalidate(roommateProfileProvider(userId)),
        ),
        data: (p) => RefreshIndicator(
          color: AppColors.primaryCoral,
          onRefresh: () async =>
              ref.invalidate(roommateProfileProvider(userId)),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              _Header(profile: p),
              const SizedBox(height: 24),
              _Section(
                title: 'Contact',
                children: [
                  _InfoTile(
                    icon: Icons.email_outlined,
                    label: 'Email',
                    value: p.email.isEmpty ? 'Private / Not shared' : p.email,
                    muted: p.email.isEmpty,
                    actionIcon: p.email.isEmpty ? null : Icons.copy_rounded,
                    actionTooltip: 'Copy email',
                    onAction: () => _copy(context, p.email, 'Email'),
                    onTap: p.email.isEmpty
                        ? null
                        : () => _launch(
                            context, Uri(scheme: 'mailto', path: p.email)),
                  ),
                  _InfoTile(
                    icon: Icons.phone_outlined,
                    label: 'Phone',
                    value: p.phone ?? 'Not shared',
                    muted: p.phone == null,
                    actionIcon: p.phone == null ? null : Icons.copy_rounded,
                    actionTooltip: 'Copy phone number',
                    onAction: () => _copy(context, p.phone!, 'Phone number'),
                    onTap: p.phone == null
                        ? null
                        : () => _launch(
                              context,
                              Uri(
                                  scheme: 'tel',
                                  path: p.phone!.replaceAll(' ', '')),
                            ),
                  ),
                  if (p.bio != null)
                    _InfoTile(
                      icon: Icons.notes_rounded,
                      label: 'About',
                      value: p.bio!,
                    ),
                ],
              ),
              const SizedBox(height: 16),
              _Section(
                title: 'Apartment membership',
                children: [
                  _InfoTile(
                    icon: Icons.home_outlined,
                    label: 'Apartment',
                    value: p.apartmentName,
                  ),
                  _InfoTile(
                    icon: Icons.verified_user_outlined,
                    label: 'Role',
                    value: (ref
                                .watch(currentApartmentProvider)
                                .valueOrNull
                                ?.isOwner(p.id) ??
                            false)
                        ? 'Main admin'
                        : (p.isAdmin ? 'Admin' : 'Member'),
                  ),
                  _InfoTile(
                    icon: Icons.event_available_outlined,
                    label: 'Joined apartment',
                    value:
                        DateFormat('d MMMM yyyy').format(p.joinedAt.toLocal()),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _Section(
                title: 'Chores',
                children: [
                  _InfoTile(
                    icon: Icons.pending_actions_outlined,
                    label: 'Assigned and pending',
                    value: '${p.choresPending}',
                  ),
                  _InfoTile(
                    icon: Icons.task_alt_rounded,
                    label: 'Completed',
                    value: '${p.choresCompleted}',
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Icon(Icons.lock_outline_rounded,
                      size: 14, color: AppColors.secondaryText),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Visible to you because you are an admin of this apartment. '
                      'Passwords and sign-in details are never shown.',
                      style: AppTypography.caption,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Future<void> _copy(
      BuildContext context, String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$what copied.')));
    }
  }

  static Future<void> _launch(BuildContext context, Uri uri) async {
    var ok = false;
    try {
      ok = await launchUrl(uri);
    } catch (_) {}
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No app found to open this.')),
      );
    }
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.profile});
  final RoommateProfile profile;

  void _openPhoto(BuildContext context) {
    final url = profile.avatarUrl;
    if (url == null) return;
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        child: GestureDetector(
          onTap: () => Navigator.pop(ctx),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.contain,
              placeholder: (_, __) => const SizedBox(
                height: 240,
                child: Center(child: CircularProgressIndicator()),
              ),
              errorWidget: (_, __, ___) => const SizedBox(
                height: 120,
                child: Center(child: Icon(Icons.broken_image_outlined)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = profile;
    return Column(
      children: [
        const SizedBox(height: 12),
        GestureDetector(
          onTap: () => _openPhoto(context),
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                colors: AppColors.brandGradient,
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.creamBackground,
              ),
              child: ElliMateAvatar(
                imageUrl: p.avatarUrl,
                name: p.name,
                radius: 56,
                fontSize: 36,
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(p.name,
            style: AppTypography.largeHeading.copyWith(fontSize: 24),
            textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: p.isAdmin
                ? AppColors.primaryCoral.withValues(alpha: 0.12)
                : AppColors.lightBorder,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            p.isAdmin ? 'Admin' : 'Member',
            style: AppTypography.small.copyWith(
              color:
                  p.isAdmin ? AppColors.primaryCoral : AppColors.secondaryText,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(title, style: AppTypography.bodySemiBold),
        ),
        Container(
          decoration: BoxDecoration(
            color: AppColors.cardSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.lightBorder),
            boxShadow: AppColors.cardShadow,
          ),
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0)
                  const Divider(
                      height: 1, indent: 52, color: AppColors.lightBorder),
                children[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.icon,
    required this.label,
    required this.value,
    this.muted = false,
    this.onTap,
    this.actionIcon,
    this.actionTooltip,
    this.onAction,
  });
  final IconData icon;
  final String label;
  final String value;
  final bool muted;
  final VoidCallback? onTap;
  final IconData? actionIcon;
  final String? actionTooltip;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Icon(icon, size: 20, color: AppColors.primaryCoral),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: AppTypography.caption),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    style: AppTypography.bodyMedium.copyWith(
                      color: muted ? AppColors.secondaryText : null,
                    ),
                  ),
                ],
              ),
            ),
            if (actionIcon != null)
              IconButton(
                icon:
                    Icon(actionIcon, size: 18, color: AppColors.secondaryText),
                tooltip: actionTooltip,
                onPressed: onAction,
              ),
          ],
        ),
      ),
    );
  }
}
