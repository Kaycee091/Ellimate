import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/constants/app_constants.dart';
import '../core/services/notification_service.dart';
import '../core/services/realtime_sync.dart';
import '../features/meetings/presentation/meeting_start_alert_host.dart';
import '../features/security/lock_screen.dart';
import 'router.dart';
import 'theme/app_theme.dart';

/// Bottom-navigation tabs: switched to with `go`, everything else is pushed.
const _tabRoutes = {'/home', '/laundry', '/chat', '/updates', '/profile'};

class ElliMateApp extends ConsumerStatefulWidget {
  const ElliMateApp({super.key});

  @override
  ConsumerState<ElliMateApp> createState() => _ElliMateAppState();
}

class _ElliMateAppState extends ConsumerState<ElliMateApp> {
  @override
  void initState() {
    super.initState();
    final router = ref.read(routerProvider);

    NotificationService.currentRoute =
        () => router.routerDelegate.currentConfiguration.uri.path;
    NotificationService.onNavigate = (route) {
      if (_tabRoutes.contains(route)) {
        router.go(route);
      } else {
        router.push(route);
      }
    };
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    // Keeps realtime/push notifications running for the signed-in user.
    ref.watch(notificationControllerProvider);
    // Roommates, roles and invitations stay in sync while the app is open.
    ref.watch(realtimeSyncProvider);

    return MaterialApp.router(
      title: AppConstants.launcherName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      routerConfig: router,
      // Optional PIN / biometric lock over every screen
      // "Meeting started" alert over any screen.
      builder: (context, child) => MeetingStartAlertHost(
        navigatorKey: router.routerDelegate.navigatorKey,
        child: AppLockGate(child: child ?? const SizedBox.shrink()),
      ),
    );
  }
}
