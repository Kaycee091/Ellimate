import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/auth/domain/auth_providers.dart';
import '../../shared/models/notification_preference.dart';
import '../constants/app_constants.dart';
import 'providers.dart';

/// Handles FCM messages received while the app is in the background or terminated.
/// Must be a top-level function annotated with `@pragma('vm:entry-point')`.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
  } catch (e) {
    debugPrint('[ElliMate] Background Firebase init failed: $e');
  }
}

/// Device-level notification plumbing: local (on-device) notifications,
/// Firebase Cloud Messaging registration and tap-to-open routing.
///
/// Notifications themselves are created by the database (see
/// supabase/migrations/003_notifications_and_membership.sql). While the app
/// is running they arrive over Supabase Realtime and are shown locally; when
/// the app is closed they arrive as FCM pushes (if Firebase is configured and
/// the `send-push` Edge Function is deployed).
class NotificationService {
  NotificationService._();

  static final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  static bool _localReady = false;
  static StreamSubscription<RemoteMessage>? _foregroundSub;
  static StreamSubscription<RemoteMessage>? _openedAppSub;
  static final Set<String> _recentNotificationIds = <String>{};

  static void _rememberNotificationId(String id) {
    if (id.isEmpty) return;
    _recentNotificationIds.add(id);
    if (_recentNotificationIds.length > 100) {
      _recentNotificationIds.remove(_recentNotificationIds.first);
    }
  }

  /// Set by the app once the router exists; used to open the screen a
  /// notification points at.
  static void Function(String route)? onNavigate;

  /// Route from a notification that launched the app before the router was
  /// ready.
  static String? pendingRoute;

  /// Returns the path of the screen currently shown (set by the app).
  static String Function()? currentRoute;

  /// The FCM token of this device, if push is available.
  static String? currentFcmToken;

  static bool get _supportsDeviceNotifications =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static bool get firebaseAvailable {
    try {
      return Firebase.apps.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Call once from main() before runApp.
  static Future<void> initialize() async {
    if (!_supportsDeviceNotifications) return;
    try {
      const androidInit =
          AndroidInitializationSettings('@drawable/ic_notification');
      const iosInit = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      await _local.initialize(
        const InitializationSettings(android: androidInit, iOS: iosInit),
        onDidReceiveNotificationResponse: (details) =>
            _handleTapPayload(details.payload),
      );

      final android = _local.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      for (final c in _channels.entries) {
        await android?.createNotificationChannel(AndroidNotificationChannel(
          c.key,
          c.value.$1,
          description: c.value.$2,
          importance: Importance.high,
        ));
      }

      // App launched by tapping a local notification
      final launch = await _local.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp == true) {
        _handleTapPayload(launch!.notificationResponse?.payload);
      }
      _localReady = true;
    } catch (e) {
      debugPrint('[ElliMate] Local notifications init failed: $e');
    }
  }

  static void _handleTapPayload(String? payload) {
    if (payload == null || payload.isEmpty) return;
    String? route;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map && decoded['route'] is String) {
        route = decoded['route'] as String;
      }
    } catch (_) {
      if (payload.startsWith('/')) route = payload;
    }
    if (route != null) navigateTo(route);
  }

  static void navigateTo(String route) {
    if (!route.startsWith('/') || route.startsWith('//')) return;
    final navigate = onNavigate;
    final onSplash = (currentRoute?.call() ?? '/') == '/';
    if (navigate != null && !onSplash) {
      navigate(route);
    } else {
      // The splash screen opens it once the user has been routed home.
      pendingRoute = route;
    }
  }

  /// Opens a route saved while the app was still starting up, if any.
  static void consumePendingRoute() {
    final route = pendingRoute;
    pendingRoute = null;
    if (route != null) navigateTo(route);
  }

  /// Android channels (the user can tune each one in the phone settings).
  /// The send-push function uses the same ids.
  static const Map<String, (String, String)> _channels = {
    AppConstants.chatNotificationChannelId: (
      'Chat messages',
      'New messages in your apartment chat'
    ),
    AppConstants.laundryNotificationChannelId: (
      'Laundry',
      'Booking confirmations and laundry reminders'
    ),
    AppConstants.updateNotificationChannelId: (
      'Apartment updates',
      'Announcements and apartment news'
    ),
    AppConstants.choresNotificationChannelId: (
      'Chores',
      'New, reassigned and completed chores'
    ),
    AppConstants.expensesNotificationChannelId: (
      'Expenses',
      'New bills, your share and payment checks'
    ),
    AppConstants.pollsNotificationChannelId: (
      'Polls',
      'New polls, reminders and results'
    ),
    AppConstants.meetingsNotificationChannelId: (
      'Meetings',
      'Meetings scheduled, changed, starting and cancelled'
    ),
    AppConstants.membershipNotificationChannelId: (
      'Roommates',
      'People joining or leaving and role changes'
    ),
  };

  static String _channelFor(String type) {
    switch (type) {
      case 'chat':
        return AppConstants.chatNotificationChannelId;
      case 'laundry':
        return AppConstants.laundryNotificationChannelId;
      case 'chore':
        return AppConstants.choresNotificationChannelId;
      case 'expense':
        return AppConstants.expensesNotificationChannelId;
      case 'poll':
        return AppConstants.pollsNotificationChannelId;
      case 'meeting':
        return AppConstants.meetingsNotificationChannelId;
      case 'system':
        return AppConstants.membershipNotificationChannelId;
      default:
        return AppConstants.updateNotificationChannelId;
    }
  }

  /// Shows a realtime notification on the device, unless that would be
  /// redundant (the user is already looking at it, or FCM will deliver it).
  static Future<void> showIfRelevant(AppNotification n) async {
    // Turned off in the user's preferences: in the list, not on the phone.
    if (!n.push) return;
    if (_recentNotificationIds.contains(n.id)) return;
    _rememberNotificationId(n.id);

    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final inForeground =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
    // In the background FCM delivers the push itself; avoid duplicates.
    if (!inForeground && firebaseAvailable) return;

    final route = n.data?['route'];
    if (inForeground && route is String && currentRoute?.call() == route) {
      return; // e.g. a chat message while the chat screen is open
    }
    await show(n);
  }

  /// Shows a notification on the device's notification shade.
  static Future<void> show(AppNotification n) async {
    await showRaw(
      id: n.id.hashCode & 0x7fffffff,
      type: n.type,
      title: n.title,
      body: n.message,
      route: (n.data?['route'] as String?) ?? '/notifications',
    );
  }

  /// Displays a local notification for either Supabase Realtime or foreground FCM.
  static Future<void> showRaw({
    required int id,
    required String type,
    required String title,
    required String body,
    String route = '/notifications',
  }) async {
    if (!_localReady) return;
    final channelId = _channelFor(type);
    try {
      await _local.show(
        id,
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            channelId,
            _channels[channelId]?.$1 ?? 'Apartment updates',
            importance: Importance.high,
            priority: Priority.high,
            icon: '@drawable/ic_notification',
            color: const Color(0xFFE86F4D),
          ),
          iOS: const DarwinNotificationDetails(),
        ),
        payload: jsonEncode({'route': route}),
      );
    } catch (e) {
      debugPrint('[ElliMate] Failed to show notification: $e');
    }
  }

  /// Asks the OS for permission to post notifications (Android 13+, iOS).
  static Future<void> requestPermission() async {
    if (!_supportsDeviceNotifications) return;
    try {
      await _local
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      await _local
          .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin>()
          ?.requestPermissions(alert: true, badge: true, sound: true);
    } catch (e) {
      debugPrint('[ElliMate] Notification permission request failed: $e');
    }
  }

  /// Registers this device for push notifications (FCM) for [userId].
  /// Does nothing when Firebase isn't configured for this build.
  static Future<StreamSubscription<String>?> registerPush({
    required String userId,
    required Future<void> Function(String token) saveToken,
  }) async {
    if (!_supportsDeviceNotifications || !firebaseAvailable) return null;
    try {
      final messaging = FirebaseMessaging.instance;
      // Permission is asked on the permission screen during onboarding; on
      // iOS the token is only useful once the user allowed alerts.
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final settings = await messaging.getNotificationSettings();
        if (settings.authorizationStatus == AuthorizationStatus.notDetermined) {
          return null;
        }
      }

      final token = await messaging.getToken();
      if (token != null) {
        currentFcmToken = token;
        await saveToken(token);
      }

      // App opened from a push while in background / terminated
      final initial = await messaging.getInitialMessage();
      final initialRoute = initial?.data['route'];
      if (initialRoute is String) navigateTo(initialRoute);

      await _openedAppSub?.cancel();
      _openedAppSub = FirebaseMessaging.onMessageOpenedApp.listen((message) {
        final route = message.data['route'];
        if (route is String) navigateTo(route);
      });

      // Foreground FCM fallback (e.g. Firebase Console test pushes or when
      // Realtime hasn't shown the same notification_id yet).
      await _foregroundSub?.cancel();
      _foregroundSub = FirebaseMessaging.onMessage.listen((message) {
        final notifId = message.data['notification_id'] as String? ?? '';
        if (notifId.isNotEmpty && _recentNotificationIds.contains(notifId)) {
          return;
        }
        final route = message.data['route'] as String?;
        if (route != null && currentRoute?.call() == route) {
          return;
        }
        final notification = message.notification;
        if (notification != null) {
          if (notifId.isNotEmpty) _rememberNotificationId(notifId);
          showRaw(
            id: (notifId.isNotEmpty ? notifId : message.messageId ?? '')
                    .hashCode &
                0x7fffffff,
            type: message.data['type'] as String? ?? 'update',
            title: notification.title ?? AppConstants.appName,
            body: notification.body ?? '',
            route: route ?? '/notifications',
          );
        }
      });

      return messaging.onTokenRefresh.listen((newToken) async {
        currentFcmToken = newToken;
        await saveToken(newToken);
      });
    } catch (e) {
      debugPrint('[ElliMate] Push registration failed: $e');
      return null;
    }
  }
}

/// Live list of the signed-in user's latest notifications.
final notificationsStreamProvider =
    StreamProvider<List<AppNotification>>((ref) {
  final userId = ref.watch(currentUserIdProvider);
  if (userId == null) return Stream.value(const []);

  return ref
      .watch(supabaseClientProvider)
      .from('notifications')
      .stream(primaryKey: ['id'])
      .eq('user_id', userId)
      .order('created_at', ascending: false)
      .limit(50)
      .map((rows) => rows.map(AppNotification.fromJson).toList());
});

final unreadNotificationCountProvider = Provider<int>((ref) {
  final list = ref.watch(notificationsStreamProvider).valueOrNull ?? const [];
  return list.where((n) => !n.isRead).length;
});

/// Keeps device notifications in sync with the signed-in user. Watch it
/// once near the root of the widget tree.
final notificationControllerProvider = Provider<void>((ref) {
  final userId = ref.watch(currentUserIdProvider);
  if (userId == null) return;

  final client = ref.watch(supabaseClientProvider);
  final appStartedAt = DateTime.now().toUtc();

  // Show new notifications on the device while the app is running.
  final channel = client
      .channel('notifications:$userId')
      .onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'notifications',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'user_id',
          value: userId,
        ),
        callback: (payload) {
          try {
            final n = AppNotification.fromJson(payload.newRecord);
            if (n.createdAt.toUtc().isBefore(appStartedAt)) return;
            // System notices mean membership/role changed (joined, removed,
            // promoted to admin): reload apartment data.
            if (n.type == 'system') {
              invalidateApartmentData(ref.invalidate);
            }
            NotificationService.showIfRelevant(n);
          } catch (e) {
            debugPrint('[ElliMate] Bad notification payload: $e');
          }
        },
      )
      .subscribe();

  StreamSubscription<String>? tokenSub;
  NotificationService.registerPush(
    userId: userId,
    saveToken: (token) => ref.read(profileRepositoryProvider).saveDeviceToken(
          userId: userId,
          token: token,
          platform:
              defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
        ),
  ).then((sub) => tokenSub = sub);

  ref.onDispose(() {
    client.removeChannel(channel);
    tokenSub?.cancel();
  });
});
