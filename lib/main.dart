import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'core/constants/app_constants.dart';
import 'core/services/notification_service.dart';
import 'core/services/pending_invite.dart';
import 'core/services/permission_onboarding.dart';
import 'app/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Supabase
  await Supabase.initialize(
    url: AppConstants.supabaseUrl,
    publishableKey: AppConstants.supabaseAnonKey,
  );

  // Initialize Firebase (optional — only works when google-services.json /
  // GoogleService-Info.plist is present; the app runs fine without it and
  // still shows in-app + on-device notifications while it is open).
  try {
    await Firebase.initializeApp();
    if (Firebase.apps.isNotEmpty) {
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    }
  } catch (e) {
    debugPrint('[ElliMate] Firebase not configured, push disabled: $e');
  }

  // An invitation link opened before signing in
  await PendingInvite.load();
  await PermissionOnboarding.load();

  // Local notifications (channels, tap handling)
  await NotificationService.initialize();

  runApp(
    const ProviderScope(
      child: ElliMateApp(),
    ),
  );
}
