import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/services/providers.dart';
import '../../../core/utils/date_time_utils.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/notification_preference.dart';
import '../../../shared/widgets/ellimate_states.dart';

/// Live (realtime) list of the user's notifications.
final notificationsListProvider = notificationsStreamProvider;

class NotificationsScreen extends ConsumerWidget {
  const NotificationsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifAsync = ref.watch(notificationsListProvider);

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/home'),
        ),
        title: Text('Notifications', style: AppTypography.sectionHeading),
        actions: [
          TextButton(
            onPressed: () async {
              final user = ref.read(currentUserProvider);
              if (user != null) {
                await ref
                    .read(profileRepositoryProvider)
                    .markAllNotificationsRead(user.id);
                ref.invalidate(notificationsListProvider);
              }
            },
            child: Text(
              'Mark all read',
              style:
                  AppTypography.small.copyWith(color: AppColors.primaryCoral),
            ),
          ),
        ],
      ),
      body: notifAsync.when(
        loading: () => const ElliMateLoading(),
        error: (_, __) =>
            const ElliMateErrorState(message: 'Unable to load notifications.'),
        data: (notifications) => RefreshIndicator(
          color: AppColors.primaryCoral,
          onRefresh: () async => ref.invalidate(notificationsListProvider),
          child: notifications.isEmpty
              ? const ElliMateEmptyState(
                  icon: Icons.notifications_none_rounded,
                  title: 'No notifications yet',
                  subtitle: 'Your apartment notifications will appear here.',
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(20),
                  itemCount: notifications.length,
                  itemBuilder: (context, i) => _NotificationCard(
                      notification: notifications[i], ref: ref),
                ),
        ),
      ),
    );
  }
}

class _NotificationCard extends StatelessWidget {
  const _NotificationCard({required this.notification, required this.ref});
  final AppNotification notification;
  final WidgetRef ref;

  IconData get _icon {
    switch (notification.type) {
      case 'chat':
        return Icons.chat_bubble_rounded;
      case 'laundry':
      case 'booking':
        return Icons.local_laundry_service_rounded;
      case 'update':
      case 'apartment':
        return Icons.campaign_rounded;
      case 'chore':
        return Icons.cleaning_services_rounded;
      case 'expense':
        return Icons.account_balance_wallet_rounded;
      case 'poll':
        return Icons.how_to_vote_rounded;
      case 'meeting':
        return Icons.groups_rounded;
      case 'system':
        return Icons.group_rounded;
      default:
        return Icons.notifications_rounded;
    }
  }

  Color get _iconColor {
    switch (notification.type) {
      case 'chat':
        return AppColors.blue;
      case 'laundry':
      case 'booking':
        return AppColors.primaryCoral;
      case 'update':
        return AppColors.success;
      case 'chore':
        return AppColors.warning;
      case 'expense':
        return AppColors.purple;
      case 'poll':
        return AppColors.blue;
      case 'meeting':
        return AppColors.success;
      case 'system':
        return AppColors.primaryNavy;
      default:
        return AppColors.purple;
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () async {
        if (!notification.isRead) {
          await ref
              .read(profileRepositoryProvider)
              .markNotificationRead(notification.id);
          ref.invalidate(notificationsListProvider);
        }
        final route = notification.data?['route'];
        if (route is String && route != '/notifications') {
          NotificationService.navigateTo(route);
        }
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: notification.isRead
              ? AppColors.cardSurface
              : AppColors.lightCoral.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: notification.isRead
                ? AppColors.lightBorder
                : AppColors.primaryCoral.withValues(alpha: 0.2),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _iconColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(_icon, color: _iconColor, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(notification.title, style: AppTypography.bodyMedium),
                  const SizedBox(height: 2),
                  Text(notification.message,
                      style: AppTypography.small,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: _iconColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          notification.categoryLabel,
                          style: AppTypography.caption.copyWith(
                            color: _iconColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          DateTimeUtils.formatNotificationStamp(
                              notification.createdAt),
                          style: AppTypography.caption,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (!notification.isRead)
              Container(
                width: 8,
                height: 8,
                margin: const EdgeInsets.only(top: 4),
                decoration: const BoxDecoration(
                  color: AppColors.primaryCoral,
                  shape: BoxShape.circle,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
