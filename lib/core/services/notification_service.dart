import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/auth/domain/auth_providers.dart';
import '../../shared/models/notification_preference.dart';
import '../constants/app_constants.dart';
import 'app_sync.dart';
import 'meeting_start_alert.dart';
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
  static String? _handledInitialMessage;
  static final Set<String> _recentNotificationIds = <String>{};

  static void _rememberNotificationId(String id) {
    if (id.isEmpty) return;
    _recentNotificationIds.add(id);
    if (_recentNotificationIds.length > 100) {
      _recentNotificationIds.remove(_recentNotificationIds.first);
    }
  }

  // ---- Meeting-start alerts ------------------------------------------

  /// android/app/src/main/res/raw/meeting_ring.wav
  static const meetingRingSound = 'meeting_ring';
  static const _ringGuardKey = 'meeting_ring_guard';

  /// Meetings this phone already rang for (kept across restarts).
  static final MeetingRingGuard ringGuard = MeetingRingGuard();
  static final _meetingStarts = StreamController<MeetingStartAlert>.broadcast();
  static final _meetingSilenced = StreamController<String>.broadcast();

  /// Meeting starts that arrive while the app is open (in-app alert).
  static Stream<MeetingStartAlert> get meetingStarts => _meetingStarts.stream;

  /// Meetings whose alert was answered (joined, opened or dismissed).
  static Stream<String> get meetingSilenced => _meetingSilenced.stream;

  static Future<void> _loadRingGuard() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      ringGuard.load(prefs.getStringList(_ringGuardKey) ?? const []);
    } catch (_) {}
  }

  static Future<void> _saveRingGuard() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_ringGuardKey, ringGuard.export());
    } catch (_) {}
  }

  /// Rings (once per meeting) and raises the in-app alert. Returns false
  /// when this meeting already rang on this phone.
  @visibleForTesting
  static Future<bool> handleMeetingStart(MeetingStartAlert alert,
      {bool showOnDevice = true}) async {
    if (!ringGuard.claim(alert.meetingId)) return false;
    unawaited(_saveRingGuard());
    final notificationId = alert.notificationId;
    if (notificationId != null) ringGuard.track(alert.meetingId, notificationId);
    _meetingStarts.add(alert);
    if (showOnDevice) {
      await showRaw(
        notificationId: notificationId,
        id: notificationId == null ? localIdFor(alert.meetingId) : null,
        type: 'meeting',
        title: alert.heading,
        body: alert.body,
        route: alert.route,
        ring: true,
      );
    }
    return true;
  }

  /// Stops a meeting-start alert: removes its notification from the shade
  /// (which also stops the ring) and closes the in-app alert.
  static Future<void> silenceMeetingStart(String meetingId,
      {Iterable<String> notificationIds = const []}) async {
    final ids = {...ringGuard.release(meetingId), ...notificationIds};
    for (final id in ids) {
      await dismiss(id);
    }
    if (_localReady) {
      try {
        await _local.cancel(localIdFor(meetingId));
      } catch (_) {}
    }
    _meetingSilenced.add(meetingId);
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
      // Rings once (about 4 s) when a meeting you can join starts. Android
      // still applies silent / vibrate mode, Do Not Disturb and the user's
      // own settings for this channel.
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        AppConstants.meetingStartNotificationChannelId,
        'Meeting started',
        description: 'Rings when a meeting you can join starts',
        importance: Importance.max,
        sound: RawResourceAndroidNotificationSound(meetingRingSound),
      ));
      await _loadRingGuard();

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
    final tap = parseTapPayload(payload);
    if (tap.notificationId != null) markOpened(tap.notificationId!);
    if (tap.route != null) navigateTo(tap.route!);
  }

  /// The route and notification id in a local notification's payload.
  /// Older payloads were a bare route.
  @visibleForTesting
  static ({String? route, String? notificationId}) parseTapPayload(
      String? payload) {
    if (payload == null || payload.isEmpty) {
      return (route: null, notificationId: null);
    }
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) {
        final route = decoded['route'];
        final id = decoded['notification_id'];
        return (
          route: route is String ? route : null,
          notificationId: id is String && id.isNotEmpty ? id : null,
        );
      }
    } catch (_) {}
    return (
      route: payload.startsWith('/') ? payload : null,
      notificationId: null
    );
  }

  /// Marks a notification read once the user opened it from the phone's
  /// notification shade. Set by [notificationControllerProvider]; taps that
  /// arrive before sign-in finishes wait in [_openedBeforeReady].
  static void Function(String notificationId)? onOpened;
  static final Set<String> _openedBeforeReady = {};

  static void markOpened(String notificationId) {
    final handler = onOpened;
    if (handler == null) {
      _openedBeforeReady.add(notificationId);
    } else {
      handler(notificationId);
    }
  }

  static void _flushOpened() {
    final handler = onOpened;
    if (handler == null) return;
    final ids = _openedBeforeReady.toList();
    _openedBeforeReady.clear();
    ids.forEach(handler);
  }

  /// A stable notification id for a database notification (String.hashCode
  /// is not guaranteed to be the same in every run or isolate).
  static int localIdFor(String notificationId) {
    var h = 0x811c9dc5;
    for (final unit in notificationId.codeUnits) {
      h ^= unit;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h & 0x7fffffff;
  }

  /// Removes a notification from the phone's notification shade, whether
  /// this app showed it (local) or Firebase did (Android tags it with the
  /// notification id; id 0). iOS: only notifications this app posted
  /// locally can be removed one by one; see [clearDeliveredIfAllRead].
  static Future<void> dismiss(String notificationId) async {
    if (!_localReady || notificationId.isEmpty) return;
    try {
      await _local.cancel(localIdFor(notificationId), tag: notificationId);
      if (defaultTargetPlatform == TargetPlatform.android) {
        await _local.cancel(0, tag: notificationId);
      }
    } catch (e) {
      debugPrint('[ElliMate] Could not remove a notification: $e');
    }
  }

  /// Notifications still shown in the phone's shade that belong to the
  /// database (tagged or with a notification id in the payload).
  static Future<Set<String>> deliveredNotificationIds() async {
    if (!_localReady) return {};
    try {
      final active = await _local.getActiveNotifications();
      final ids = <String>{};
      for (final a in active) {
        final tag = a.tag;
        if (tag != null && _uuid.hasMatch(tag)) ids.add(tag);
        final fromPayload = parseTapPayload(a.payload).notificationId;
        if (fromPayload != null) ids.add(fromPayload);
      }
      return ids;
    } catch (_) {
      return {};
    }
  }

  static final _uuid = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
      caseSensitive: false);

  /// Removes everything this app shows in the notification shade (sign-out).
  static Future<void> clearAll() async {
    if (!_localReady) return;
    try {
      await _local.cancelAll();
    } catch (_) {}
  }

  /// iOS cannot remove one pushed notification at a time from the app:
  /// once everything is read, clear what is still shown (best effort).
  static Future<void> clearDeliveredIfAllRead(int unread) async {
    if (!_localReady || unread > 0) return;
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    try {
      await _local.cancelAll();
    } catch (_) {}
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
    // A meeting you can join just started: ring once and raise the alert.
    final alert = meetingStartFrom(
        type: n.type,
        data: n.data,
        title: n.title,
        body: n.message,
        notificationId: n.id);
    if (alert != null) {
      await handleMeetingStart(alert);
      return;
    }
    await show(n);
  }

  /// Shows a notification on the device's notification shade.
  static Future<void> show(AppNotification n) async {
    await showRaw(
      notificationId: n.id,
      type: n.type,
      title: n.title,
      body: n.message,
      route: (n.data?['route'] as String?) ?? '/notifications',
    );
  }

  /// Displays a local notification for either Supabase Realtime or
  /// foreground FCM. With a [notificationId] it carries the same Android tag
  /// as the Firebase push for that notification, so one replaces the other
  /// instead of stacking, and reading it anywhere can remove it.
  static Future<void> showRaw({
    String? notificationId,
    int? id,
    required String type,
    required String title,
    required String body,
    String route = '/notifications',
    bool ring = false,
  }) async {
    if (!_localReady) return;
    final channelId =
        ring ? AppConstants.meetingStartNotificationChannelId : _channelFor(type);
    final hasDbId = notificationId != null && notificationId.isNotEmpty;
    try {
      await _local.show(
        hasDbId ? localIdFor(notificationId) : (id ?? 0),
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            channelId,
            ring
                ? 'Meeting started'
                : (_channels[channelId]?.$1 ?? 'Apartment updates'),
            importance: ring ? Importance.max : Importance.high,
            priority: ring ? Priority.max : Priority.high,
            icon: '@drawable/ic_notification',
            color: const Color(0xFFE86F4D),
            tag: hasDbId ? notificationId : null,
            // Phones on Android 7 and older use the sound given here.
            sound: ring
                ? const RawResourceAndroidNotificationSound(meetingRingSound)
                : null,
            category: ring ? AndroidNotificationCategory.event : null,
            visibility: ring ? NotificationVisibility.public : null,
          ),
          iOS: DarwinNotificationDetails(
            threadIdentifier: type,
            // Standard alert sound; silent mode and Focus still apply.
            presentSound: ring ? true : null,
            presentAlert: ring ? true : null,
            presentBanner: ring ? true : null,
            interruptionLevel: ring ? InterruptionLevel.active : null,
          ),
        ),
        payload: jsonEncode({
          'route': route,
          if (hasDbId) 'notification_id': notificationId,
        }),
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

      // App opened from a push while in background / terminated: mark it
      // read and open its screen.
      void opened(RemoteMessage message) {
        final id = message.data['notification_id'];
        if (id is String && id.isNotEmpty) markOpened(id);
        final route = message.data['route'];
        if (route is String) navigateTo(route);
      }

      final initial = await messaging.getInitialMessage();
      if (initial != null && _handledInitialMessage != initial.messageId) {
        // getInitialMessage keeps returning it after a sign-out/sign-in.
        _handledInitialMessage = initial.messageId;
        opened(initial);
      }

      await _openedAppSub?.cancel();
      _openedAppSub = FirebaseMessaging.onMessageOpenedApp.listen(opened);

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
        final alert = meetingStartFrom(
          type: message.data['type'] as String?,
          data: message.data,
          title: notification?.title ?? 'Meeting started',
          body: notification?.body ?? '',
          notificationId: notifId,
        );
        if (alert != null) {
          if (notifId.isNotEmpty) _rememberNotificationId(notifId);
          unawaited(handleMeetingStart(alert));
          return;
        }
        if (notification != null) {
          if (notifId.isNotEmpty) _rememberNotificationId(notifId);
          showRaw(
            notificationId: notifId.isNotEmpty ? notifId : null,
            id: localIdFor(message.messageId ?? ''),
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

/// How many notifications the list keeps live.
const notificationsListLimit = 50;

/// Live list of the signed-in user's latest notifications. The database is
/// the source of truth: read state and deletions made on any device arrive
/// here over Realtime (and are refetched after a reconnect).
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
      .limit(notificationsListLimit)
      .map((rows) => rows.map(AppNotification.fromJson).toList());
});

final unreadNotificationCountProvider = Provider<int>((ref) {
  final list = ref.watch(notificationsStreamProvider).valueOrNull ?? const [];
  return list.where((n) => !n.isRead).length;
});

/// Notifications that were unread in [before] and are now read, or were
/// deleted, in [after]: their entries in the phone's notification shade
/// should go. One that only dropped off the end of a full list (pushed out
/// by newer ones) was not deleted and stays.
Set<String> notificationsToDismiss(
  List<AppNotification> before,
  List<AppNotification> after, {
  int limit = notificationsListLimit,
}) {
  final now = {for (final n in after) n.id: n};
  DateTime? oldestKept;
  for (final n in after) {
    if (oldestKept == null || n.createdAt.isBefore(oldestKept)) {
      oldestKept = n.createdAt;
    }
  }
  final full = after.length >= limit;
  final dismiss = <String>{};
  for (final b in before) {
    if (b.isRead) continue; // already handled when it was read
    final current = now[b.id];
    if (current != null) {
      if (current.isRead) dismiss.add(b.id);
    } else if (!full ||
        (oldestKept != null && b.createdAt.isAfter(oldestKept))) {
      dismiss.add(b.id); // deleted
    }
  }
  return dismiss;
}

/// Keeps device notifications in sync with the signed-in user. Watch it
/// once near the root of the widget tree.
final notificationControllerProvider = Provider<void>((ref) {
  final userId = ref.watch(currentUserIdProvider);
  if (userId == null) {
    // Signed out: nothing of the previous account stays on the phone.
    if (_lastSignedInUser != null) {
      _lastSignedInUser = null;
      NotificationService.onOpened = null;
      unawaited(NotificationService.clearAll());
    }
    return;
  }
  _lastSignedInUser = userId;

  final client = ref.watch(supabaseClientProvider);
  final profiles = ref.read(profileRepositoryProvider);
  final appStartedAt = DateTime.now().toUtc();

  // Opened from the notification shade: read everywhere, gone from shade.
  NotificationService.onOpened = (id) {
    unawaited(NotificationService.dismiss(id));
    unawaited(profiles.markNotificationRead(id));
  };
  NotificationService._flushOpened();

  // Read or deleted (here, in the app on another phone, or by the server):
  // remove it from this phone's notification shade too.
  ref.listen<AsyncValue<List<AppNotification>>>(notificationsStreamProvider,
      (prev, next) {
    final before = prev?.valueOrNull;
    final after = next.valueOrNull;
    if (before == null || after == null) return;
    for (final id in notificationsToDismiss(before, after)) {
      unawaited(NotificationService.dismiss(id));
    }
    unawaited(NotificationService.clearDeliveredIfAllRead(
        after.where((n) => !n.isRead).length));
  });

  // Whatever is still in the shade but was read or deleted meanwhile (for
  // example on another phone while this one was in the background).
  Future<void> reconcileShade() async {
    final shown = await NotificationService.deliveredNotificationIds();
    if (shown.isEmpty) return;
    try {
      final rows = await client
          .from('notifications')
          .select('id, is_read')
          .inFilter('id', shown.toList());
      final unread = {
        for (final r in rows as List)
          if (r['is_read'] != true) r['id'] as String,
      };
      // Not returned = deleted, or not this account's (RLS): remove too.
      for (final id in shown.difference(unread)) {
        await NotificationService.dismiss(id);
      }
    } catch (_) {
      // Offline: the next resume or network-back tries again.
    }
  }

  unawaited(reconcileShade());
  ref.listen(syncPulseProvider, (_, __) {
    ref.invalidate(notificationsStreamProvider);
    unawaited(reconcileShade());
  });

  // Show new notifications on the device while the app is running.
  final channel = client
      .channel('notifications:$userId:${DateTime.now().microsecondsSinceEpoch}')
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
  var disposed = false;
  NotificationService.registerPush(
    userId: userId,
    saveToken: (token) => profiles.saveDeviceToken(
      userId: userId,
      token: token,
      platform: defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
    ),
  ).then((sub) {
    // Signed out (or switched account) before registration finished.
    if (disposed) {
      sub?.cancel();
    } else {
      tokenSub = sub;
    }
  });

  ref.onDispose(() {
    disposed = true;
    client.removeChannel(channel);
    tokenSub?.cancel();
  });
});

String? _lastSignedInUser;
