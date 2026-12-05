import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../../core/constants/app_constants.dart';
import '../../core/security/app_lock_controller.dart';
import '../../core/services/notification_service.dart';
import '../../core/services/permission_onboarding.dart';
import '../../shared/widgets/ellimate_button.dart';

/// One first-run step: explains notifications and asks only when the user
/// taps "Turn on notifications". Nothing else is requested up front:
/// camera, photos and files go through the system pickers when first used,
/// and the app lock is opt-in from Profile. "Not now" is always available.
class PermissionsScreen extends ConsumerStatefulWidget {
  const PermissionsScreen({super.key});

  @override
  ConsumerState<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends ConsumerState<PermissionsScreen> {
  PermissionStatus? _notifications;
  bool _asking = false;
  bool _askedOnce = false;

  @override
  void initState() {
    super.initState();
    Permission.notification.status.then((s) {
      if (mounted) setState(() => _notifications = s);
    });
  }

  Future<void> _allowNotifications() async {
    setState(() => _asking = true);
    try {
      final status = await AppLockController.whileSuspended(() async {
        await NotificationService.requestPermission();
        if (NotificationService.firebaseAvailable &&
            defaultTargetPlatform == TargetPlatform.iOS) {
          await FirebaseMessaging.instance.requestPermission();
        }
        return Permission.notification.status;
      });
      if (!mounted) return;
      setState(() {
        _notifications = status;
        _askedOnce = true;
      });
      // Register this phone for pushes now that alerts are allowed.
      ref.invalidate(notificationControllerProvider);
      if (status.isGranted || status.isLimited) await _finish();
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  Future<void> _finish() async {
    await PermissionOnboarding.markDone();
    if (mounted) context.go('/home');
  }

  @override
  Widget build(BuildContext context) {
    final status = _notifications;
    final granted = status?.isGranted == true || status?.isLimited == true;
    final blocked = status?.isPermanentlyDenied == true;

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppColors.creamBackground,
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: AppColors.lightCoral,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Icon(Icons.notifications_active_outlined,
                    color: AppColors.primaryCoral, size: 32),
              ),
              const SizedBox(height: 20),
              Text('Stay in the loop', style: AppTypography.screenHeading),
              const SizedBox(height: 8),
              Text(
                'Turn on notifications to hear about new messages, chores, '
                'bills, polls and laundry, even when ${AppConstants.appName} '
                'is closed. You can choose which kinds later in Profile → '
                'Notifications.',
                style:
                    AppTypography.body.copyWith(color: AppColors.secondaryText),
              ),
              const SizedBox(height: 28),
              if (granted)
                ElliMateButton(label: 'Continue', onPressed: _finish)
              else if (blocked) ...[
                Text(
                  'Notifications are turned off for '
                  '${AppConstants.launcherName} in the phone settings.',
                  style: AppTypography.small,
                ),
                const SizedBox(height: 12),
                ElliMateButton(
                  label: 'Open app settings',
                  onPressed: () =>
                      AppLockController.whileSuspended(openAppSettings),
                ),
              ] else
                ElliMateButton(
                  label: 'Turn on notifications',
                  isLoading: _asking,
                  onPressed: _allowNotifications,
                ),
              if (!granted) ...[
                const SizedBox(height: 8),
                Center(
                  child: TextButton(
                    onPressed: _finish,
                    child: const Text('Not now'),
                  ),
                ),
              ],
              if (_askedOnce && !granted)
                Text(
                  'No problem. You can turn them on any time from Profile → '
                  'App permissions.',
                  textAlign: TextAlign.center,
                  style: AppTypography.small,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
