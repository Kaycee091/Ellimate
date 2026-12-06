import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../chat/presentation/chat_screen.dart' show chatUnreadCountProvider;
import '../../chat/voice/voice_note_player.dart' show VoiceNoteMiniPlayer;
import '../../meetings/presentation/meetings_screen.dart' show meetingsProvider;

class MainShell extends ConsumerWidget {
  const MainShell({super.key, required this.child});

  final Widget child;

  int _getSelectedIndex(BuildContext context) {
    final location = GoRouterState.of(context).matchedLocation;
    if (location.startsWith('/home')) return 0;
    if (location.startsWith('/laundry')) return 1;
    if (location.startsWith('/chat')) return 2;
    if (location.startsWith('/meetings')) return 3;
    if (location.startsWith('/updates')) return 4;
    if (location.startsWith('/profile')) return 5;
    return 0;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedIndex = _getSelectedIndex(context);
    final chatUnread = selectedIndex == 2
        ? 0
        : ref.watch(chatUnreadCountProvider).valueOrNull ?? 0;
    // A dot on Meetings while one the user can join is live.
    final liveMeetings = selectedIndex == 3
        ? 0
        : (ref.watch(meetingsProvider).valueOrNull ?? const [])
            .where((m) => m.isLive)
            .length;

    // Signed in but not (or no longer) in an apartment, e.g. removed by the
    // admin: go to apartment setup instead of showing empty screens.
    // Only on a confirmed answer: while the apartment reloads (e.g. right
    // after joining) Riverpod still holds the previous value, which can be
    // the "no apartment" from before the join.
    final apartment = ref.watch(currentApartmentProvider);
    final userId = ref.watch(currentUserIdProvider);
    if (shouldLeaveForSetup(userId: userId, apartment: apartment)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) context.go('/apartment/setup');
      });
    }

    return Scaffold(
      body: child,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: AppColors.white,
          boxShadow: [
            BoxShadow(
              color: AppColors.primaryNavy.withValues(alpha: 0.08),
              blurRadius: 20,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Keeps a voice note audible (and stoppable) on other pages.
              const VoiceNoteMiniPlayer(),
              BottomNavigationBar(
            currentIndex: selectedIndex,
            backgroundColor: AppColors.white,
            selectedItemColor: AppColors.primaryCoral,
            unselectedItemColor: AppColors.secondaryText,
            selectedLabelStyle: AppTypography.caption.copyWith(
              color: AppColors.primaryCoral,
              fontWeight: FontWeight.w600,
            ),
            unselectedLabelStyle: AppTypography.caption,
            type: BottomNavigationBarType.fixed,
            elevation: 0,
            onTap: (index) {
              switch (index) {
                case 0:
                  context.go('/home');
                case 1:
                  context.go('/laundry');
                case 2:
                  context.go('/chat');
                case 3:
                  context.go('/meetings');
                case 4:
                  context.go('/updates');
                case 5:
                  context.go('/profile');
              }
            },
            items: [
              _navItem(Icons.home_rounded, Icons.home_outlined, 'Home', 0,
                  selectedIndex),
              _navItem(
                  Icons.local_laundry_service_rounded,
                  Icons.local_laundry_service_outlined,
                  'Laundry',
                  1,
                  selectedIndex),
              _navItem(Icons.chat_bubble_rounded,
                  Icons.chat_bubble_outline_rounded, 'Chat', 2, selectedIndex,
                  badge: chatUnread),
              _navItem(Icons.groups_rounded, Icons.groups_outlined,
                  'Meetings', 3, selectedIndex,
                  badge: liveMeetings, badgeIsLive: true),
              _navItem(Icons.campaign_rounded, Icons.campaign_outlined,
                  'Updates', 4, selectedIndex),
              _navItem(Icons.person_rounded, Icons.person_outline_rounded,
                  'Profile', 5, selectedIndex),
            ],
          ),
            ],
          ),
        ),
      ),
    );
  }

  BottomNavigationBarItem _navItem(
    IconData filled,
    IconData outline,
    String label,
    int index,
    int selected, {
    int badge = 0,
    bool badgeIsLive = false,
  }) {
    final icon = Icon(index == selected ? filled : outline, size: 24);
    return BottomNavigationBarItem(
      icon: badge > 0 && badgeIsLive
          ? Badge(backgroundColor: AppColors.success, child: icon)
          : badge > 0
          ? Badge(
              label: Text(badge > 99 ? '99+' : '$badge'),
              backgroundColor: AppColors.primaryCoral,
              child: icon,
            )
          : icon,
      label: label,
      tooltip: badge > 0
          ? (badgeIsLive ? '$label, live now' : '$label, $badge unread')
          : label,
    );
  }
}

/// Whether the signed-in user is confirmed to have no apartment (removed by
/// an admin, left on another device), so the shell should go to setup.
/// Never while the apartment is still loading or reloading.
bool shouldLeaveForSetup({
  required String? userId,
  required AsyncValue<Apartment?> apartment,
}) =>
    userId != null &&
    apartment is AsyncData<Apartment?> &&
    !apartment.isLoading &&
    apartment.value == null;
