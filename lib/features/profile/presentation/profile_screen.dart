import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/security/app_lock_controller.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_states.dart';
import 'profile_settings.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileAsync = ref.watch(currentProfileProvider);
    final apartmentAsync = ref.watch(currentApartmentProvider);
    final membershipAsync = ref.watch(currentMembershipProvider);

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      body: profileAsync.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: 'Unable to load profile.',
          onRetry: () => ref.invalidate(currentProfileProvider),
        ),
        data: (profile) {
          final name = profile?.name ?? 'Unknown';
          final role =
              membershipAsync.value?.role == 'admin' ? 'Admin' : 'Member';
          final apartmentName = apartmentAsync.value?.name ?? '';

          return SafeArea(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  // Profile header
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 28),
                    decoration: const BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.only(
                        bottomLeft: Radius.circular(24),
                        bottomRight: Radius.circular(24),
                      ),
                    ),
                    child: Column(
                      children: [
                        Stack(
                          alignment: Alignment.bottomRight,
                          children: [
                            ElliMateAvatar(
                              imageUrl: profile?.avatarUrl,
                              name: name,
                              radius: 44,
                            ),
                            Container(
                              width: 28,
                              height: 28,
                              decoration: const BoxDecoration(
                                color: AppColors.primaryCoral,
                                shape: BoxShape.circle,
                              ),
                              child: IconButton(
                                padding: EdgeInsets.zero,
                                icon: const Icon(Icons.edit_rounded,
                                    size: 14, color: AppColors.white),
                                onPressed: () =>
                                    context.push('/settings/account'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(name, style: AppTypography.sectionHeading),
                        const SizedBox(height: 2),
                        if (apartmentName.isNotEmpty)
                          Text(
                            apartmentName,
                            style: AppTypography.small
                                .copyWith(color: AppColors.primaryCoral),
                          ),
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: AppColors.lightCoral,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            role,
                            style: AppTypography.caption.copyWith(
                              color: AppColors.primaryCoral,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 20),

                  // Every setting, grouped under headings (no separate
                  // settings page)
                  for (final section in profileSettingsSections(
                    showAppPermissions: !kIsWeb,
                  )) ...[
                    _SectionHeading(section.title),
                    _ProfileMenu(entries: section.entries),
                    const SizedBox(height: 16),
                  ],
                  const SizedBox(height: 12),

                  // Logout
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: _LogoutTile(ref: ref),
                  ),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: AppTypography.small.copyWith(
                color: AppColors.secondaryText,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
      );
}

class _ProfileMenu extends StatelessWidget {
  const _ProfileMenu({required this.entries});
  final List<SettingsEntry> entries;

  Future<void> _open(BuildContext context, SettingsEntry entry) async {
    if (entry.route != null) {
      // Pushed on top of Profile so Back returns here
      context.push(entry.route!);
      return;
    }
    switch (entry.action!) {
      case SettingsAction.appPermissions:
        await AppLockController.whileSuspended(openAppSettings);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.lightBorder),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        children: [
          for (var i = 0; i < entries.length; i++) ...[
            ListTile(
              key: ValueKey('settings:${entries[i].label}'),
              leading: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.lightCoral,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(entries[i].icon,
                    color: AppColors.primaryCoral, size: 20),
              ),
              title: Text(entries[i].label, style: AppTypography.body),
              subtitle: entries[i].subtitle == null
                  ? null
                  : Text(entries[i].subtitle!, style: AppTypography.caption),
              trailing: Icon(
                  entries[i].route != null
                      ? Icons.arrow_forward_ios_rounded
                      : Icons.open_in_new_rounded,
                  size: 14,
                  color: AppColors.secondaryText),
              onTap: () => _open(context, entries[i]),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            if (i < entries.length - 1)
              const Divider(
                  height: 1, indent: 68, color: AppColors.lightBorder),
          ],
        ],
      ),
    );
  }
}

class _LogoutTile extends ConsumerWidget {
  const _LogoutTile({required this.ref});
  final WidgetRef ref;

  @override
  Widget build(BuildContext context, WidgetRef widgetRef) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.lightBorder),
      ),
      child: ListTile(
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: AppColors.error.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(Icons.logout_rounded,
              color: AppColors.error, size: 20),
        ),
        title: Text(
          'Log out',
          style: AppTypography.body.copyWith(color: AppColors.error),
        ),
        onTap: () => _confirmLogout(context, widgetRef),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    );
  }

  void _confirmLogout(BuildContext context, WidgetRef widgetRef) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text('Are you sure you want to log out of ElliMate?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await widgetRef.read(authRepositoryProvider).signOut();
              if (context.mounted) context.go('/welcome');
            },
            child: Text(
              'Log Out',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
  }
}
