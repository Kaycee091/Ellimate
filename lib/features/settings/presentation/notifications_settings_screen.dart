import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/security/app_lock_controller.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/notification_preference.dart';
import '../../../shared/widgets/ellimate_states.dart';

final notifPrefsProvider = FutureProvider<NotificationPreference?>((ref) async {
  // The id only: not reloaded on every hourly token refresh. Changes made on
  // another device arrive over Realtime (core/services/realtime_sync.dart).
  final userId = ref.watch(currentUserIdProvider);
  if (userId == null) return null;
  return ref
      .read(profileRepositoryProvider)
      .fetchNotificationPreferences(userId);
});

class NotificationsSettingsScreen extends ConsumerStatefulWidget {
  const NotificationsSettingsScreen({super.key});

  @override
  ConsumerState<NotificationsSettingsScreen> createState() =>
      _NotificationsSettingsScreenState();
}

class _NotificationsSettingsScreenState
    extends ConsumerState<NotificationsSettingsScreen> {
  bool _laundryReminders = true;
  bool _chatMessages = true;
  bool _apartmentUpdates = true;
  bool _bookingConfirmations = true;
  bool _chores = true;
  bool? _expenses; // null = not available yet
  bool _enabled = true;
  bool? _polls;
  bool? _membership;
  bool? _meetings;
  bool _initialized = false;
  bool _isSaving = false;
  bool _saveQueued = false;

  void _initFromPrefs(NotificationPreference? prefs) {
    if (prefs != null && !_initialized) {
      _laundryReminders = prefs.laundryReminders;
      _chatMessages = prefs.chatMessages;
      _apartmentUpdates = prefs.apartmentUpdates;
      _bookingConfirmations = prefs.bookingConfirmations;
      _chores = prefs.chores;
      _expenses = prefs.expenses;
      _enabled = prefs.enabled;
      _polls = prefs.polls;
      _membership = prefs.membership;
      _meetings = prefs.meetings;
      _initialized = true;
    }
  }

  Future<void> _save() async {
    if (_isSaving) {
      // A save is in flight: save again when it finishes so this change
      // is not lost.
      _saveQueued = true;
      return;
    }
    setState(() => _isSaving = true);

    try {
      final user = ref.read(currentUserProvider);
      if (user == null) return;

      await ref.read(profileRepositoryProvider).updateNotificationPreferences(
            userId: user.id,
            laundryReminders: _laundryReminders,
            chatMessages: _chatMessages,
            apartmentUpdates: _apartmentUpdates,
            bookingConfirmations: _bookingConfirmations,
            chores: _chores,
            expenses: _expenses,
            enabled: _polls != null ? _enabled : null,
            polls: _polls,
            membership: _membership,
            meetings: _meetings,
          );

      ref.invalidate(notifPrefsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Notification preferences saved!')),
        );
      }
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
    if (_saveQueued && mounted) {
      _saveQueued = false;
      await _save();
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefsAsync = ref.watch(notifPrefsProvider);

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('Notifications', style: AppTypography.sectionHeading),
        actions: [
          if (_isSaving)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.primaryCoral),
              ),
            ),
        ],
      ),
      body: prefsAsync.when(
        loading: () => const ElliMateLoading(),
        error: (_, __) => ElliMateErrorState(
          message: 'Unable to load notification preferences.',
          onRetry: () => ref.invalidate(notifPrefsProvider),
        ),
        data: (prefs) {
          _initFromPrefs(prefs);
          return SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Choose which alerts appear on your phone. Everything is still listed on the Notifications page.',
                  style: AppTypography.body
                      .copyWith(color: AppColors.secondaryText),
                ),
                const SizedBox(height: 20),
                if (_polls != null) ...[
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.cardSurface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.lightBorder),
                      boxShadow: AppColors.cardShadow,
                    ),
                    child: _NotifToggle(
                      icon: Icons.notifications_active_outlined,
                      title: 'Phone notifications',
                      subtitle: _enabled
                          ? 'On for the types below'
                          : 'No phone alerts. The in-app list still updates.',
                      value: _enabled,
                      onChanged: (v) {
                        setState(() => _enabled = v);
                        _save();
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                const _PhonePermissionNote(),
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: _enabled ? 1 : 0.45,
                  child: IgnorePointer(
                    ignoring: !_enabled,
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.cardSurface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppColors.lightBorder),
                        boxShadow: AppColors.cardShadow,
                      ),
                      child: Column(
                        children: [
                          _NotifToggle(
                            icon: Icons.local_laundry_service_rounded,
                            title: 'Laundry reminders',
                            subtitle: 'Get notified when your turn starts',
                            value: _laundryReminders,
                            onChanged: (v) {
                              setState(() => _laundryReminders = v);
                              _save();
                            },
                          ),
                          const Divider(
                              height: 1,
                              indent: 68,
                              color: AppColors.lightBorder),
                          _NotifToggle(
                            icon: Icons.chat_bubble_outline_rounded,
                            title: 'Chat messages',
                            subtitle: 'Get notified about new messages',
                            value: _chatMessages,
                            onChanged: (v) {
                              setState(() => _chatMessages = v);
                              _save();
                            },
                          ),
                          const Divider(
                              height: 1,
                              indent: 68,
                              color: AppColors.lightBorder),
                          _NotifToggle(
                            icon: Icons.campaign_outlined,
                            title: 'Apartment updates',
                            subtitle: 'Get notified about important updates',
                            value: _apartmentUpdates,
                            onChanged: (v) {
                              setState(() => _apartmentUpdates = v);
                              _save();
                            },
                          ),
                          const Divider(
                              height: 1,
                              indent: 68,
                              color: AppColors.lightBorder),
                          _NotifToggle(
                            icon: Icons.check_circle_outline_rounded,
                            title: 'Booking confirmations',
                            subtitle:
                                'Get notified when bookings are confirmed',
                            value: _bookingConfirmations,
                            onChanged: (v) {
                              setState(() => _bookingConfirmations = v);
                              _save();
                            },
                          ),
                          const Divider(
                              height: 1,
                              indent: 68,
                              color: AppColors.lightBorder),
                          _NotifToggle(
                            icon: Icons.cleaning_services_outlined,
                            title: 'Chores',
                            subtitle: 'New, reassigned and completed chores',
                            value: _chores,
                            onChanged: (v) {
                              setState(() => _chores = v);
                              _save();
                            },
                          ),
                          if (_expenses != null) ...[
                            const Divider(
                                height: 1,
                                indent: 68,
                                color: AppColors.lightBorder),
                            _NotifToggle(
                              icon: Icons.account_balance_wallet_outlined,
                              title: 'Expenses',
                              subtitle:
                                  'New bills, your share and payment checks',
                              value: _expenses!,
                              onChanged: (v) {
                                setState(() => _expenses = v);
                                _save();
                              },
                            ),
                          ],
                          if (_polls != null) ...[
                            const Divider(
                                height: 1,
                                indent: 68,
                                color: AppColors.lightBorder),
                            _NotifToggle(
                              icon: Icons.how_to_vote_outlined,
                              title: 'Polls',
                              subtitle: 'New polls, reminders and results',
                              value: _polls!,
                              onChanged: (v) {
                                setState(() => _polls = v);
                                _save();
                              },
                            ),
                          ],
                          if (_meetings != null) ...[
                            const Divider(
                                height: 1,
                                indent: 68,
                                color: AppColors.lightBorder),
                            _NotifToggle(
                              icon: Icons.groups_outlined,
                              title: 'Meetings',
                              subtitle:
                                  'Scheduled, changed and cancelled. Rings once '
                                  'when a meeting you can join starts',
                              value: _meetings!,
                              onChanged: (v) {
                                setState(() => _meetings = v);
                                _save();
                              },
                            ),
                          ],
                          if (_membership != null) ...[
                            const Divider(
                                height: 1,
                                indent: 68,
                                color: AppColors.lightBorder),
                            _NotifToggle(
                              icon: Icons.group_outlined,
                              title: 'Roommates',
                              subtitle:
                                  'People joining or leaving, role changes',
                              value: _membership!,
                              onChanged: (v) {
                                setState(() => _membership = v);
                                _save();
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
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

class _NotifToggle extends StatelessWidget {
  const _NotifToggle({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: AppColors.lightCoral,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: AppColors.primaryCoral, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: AppTypography.bodyMedium),
                  Text(subtitle, style: AppTypography.caption),
                ],
              ),
            ),
            Switch(
              value: value,
              onChanged: onChanged,
              activeThumbColor: AppColors.primaryCoral,
            ),
          ],
        ),
      ),
    );
  }
}

/// Explains that the phone itself must allow notifications, and opens
/// the app's system settings (Android / iOS) when they are blocked.
class _PhonePermissionNote extends StatelessWidget {
  const _PhonePermissionNote();

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return const SizedBox.shrink();
    return FutureBuilder<PermissionStatus>(
      future: Permission.notification.status,
      builder: (context, snap) {
        final status = snap.data;
        if (status == null || status.isGranted || status.isLimited) {
          return const SizedBox.shrink();
        }
        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.warning.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Notifications are blocked on this phone',
                  style: AppTypography.bodySemiBold),
              const SizedBox(height: 4),
              Text(
                'ElliMate cannot show alerts until you allow them in the '
                "phone's settings (Settings → Apps → Ellimate → "
                'Notifications). You will still see everything in the app, '
                'but meeting starts cannot ring.',
                style: AppTypography.small,
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => AppLockController.whileSuspended(() async {
                  // Once declined for good, only the phone settings can
                  // turn it back on.
                  if (status.isPermanentlyDenied) {
                    await openAppSettings();
                    return;
                  }
                  final result = await Permission.notification.request();
                  if (!result.isGranted && !result.isLimited) {
                    await openAppSettings();
                  }
                }),
                icon: const Icon(Icons.settings_outlined, size: 18),
                label: const Text('Allow notifications'),
              ),
            ],
          ),
        );
      },
    );
  }
}
