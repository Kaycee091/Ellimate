import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/services/pending_invite.dart';
import '../core/services/permission_onboarding.dart';
import '../features/onboarding/permissions_screen.dart';
import '../core/services/providers.dart';
import '../features/auth/presentation/splash_screen.dart';
import '../features/auth/presentation/welcome_screen.dart';
import '../features/auth/presentation/login_screen.dart';
import '../features/auth/presentation/register_screen.dart';
import '../features/auth/presentation/forgot_password_screen.dart';
import '../features/auth/presentation/verify_otp_screen.dart';
import '../features/auth/presentation/verify_recovery_otp_screen.dart';
import '../features/auth/presentation/set_new_password_screen.dart';
import '../features/apartment/presentation/apartment_setup_screen.dart';
import '../features/apartment/presentation/create_apartment_screen.dart';
import '../features/apartment/presentation/join_apartment_screen.dart';
import '../features/home/presentation/main_shell.dart';
import '../features/home/presentation/home_screen.dart';
import '../features/laundry/presentation/laundry_screen.dart';
import '../features/laundry/presentation/book_laundry_screen.dart';
import '../features/laundry/presentation/laundry_history_screen.dart';
import '../features/chat/presentation/chat_screen.dart';
import '../features/updates/presentation/updates_screen.dart';
import '../features/updates/presentation/create_update_screen.dart';
import '../features/roommates/presentation/roommates_screen.dart';
import '../features/roommates/presentation/roommate_profile_screen.dart';
import '../features/chores/presentation/chores_screen.dart';
import '../features/chores/presentation/chore_form_screen.dart';
import '../shared/models/chore.dart';
import '../shared/models/expense.dart';
import '../features/expenses/presentation/expenses_screen.dart';
import '../features/expenses/presentation/expense_details_screen.dart';
import '../features/expenses/presentation/expense_form_screen.dart';
import '../features/profile/presentation/profile_screen.dart';
import '../features/settings/presentation/account_details_screen.dart';
import '../features/settings/presentation/notifications_settings_screen.dart';
import '../features/settings/presentation/apartment_settings_screen.dart';
import '../features/settings/presentation/privacy_screen.dart';
import '../features/settings/presentation/help_support_screen.dart';
import '../features/settings/presentation/support_request_screen.dart';
import '../features/settings/presentation/about_screen.dart';
import '../features/settings/presentation/activity_screen.dart';
import '../features/notifications/presentation/notifications_screen.dart';
import '../features/polls/presentation/polls_screen.dart';
import '../features/polls/presentation/poll_detail_screen.dart';
import '../features/polls/presentation/poll_form_screen.dart';
import '../features/security/app_lock_settings_screen.dart';
import '../features/meetings/presentation/meetings_screen.dart';
import '../features/meetings/presentation/meeting_form_screen.dart';
import '../features/meetings/presentation/meeting_detail_screen.dart';
import '../features/meetings/presentation/meeting_room_screen.dart';
import '../shared/models/meeting.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>();
final _shellNavigatorKey = GlobalKey<NavigatorState>();

// -----------------------------------------------------------------------
// Auth state change notifier for GoRouter's refreshListenable.
//
// This ChangeNotifier listens to Supabase auth state events and calls
// notifyListeners() so GoRouter re-evaluates its redirect function.
//
// CRITICAL: This pattern avoids recreating the GoRouter instance when
// auth state changes. Recreating the router on Flutter Web resets the
// browser URL to initialLocation ('/'), which appears as a page refresh.
// -----------------------------------------------------------------------
class _AuthStateNotifier extends ChangeNotifier {
  _AuthStateNotifier() {
    _subscription =
        Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      switch (data.event) {
        case AuthChangeEvent.passwordRecovery:
          // A recovery OTP was verified: the user now holds a session, but
          // must set a new password before being let into the app.
          passwordRecoveryInProgress = true;
        case AuthChangeEvent.signedOut:
          passwordRecoveryInProgress = false;
        default:
          break;
      }
      notifyListeners();
    });
  }

  late final StreamSubscription<AuthState> _subscription;

  /// True between verifying a password-recovery code and signing out after
  /// the new password is saved.
  bool passwordRecoveryInProgress = false;

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  // Create the notifier once; GoRouter will call notifyListeners internally
  // to re-run the redirect — without tearing down and rebuilding the router.
  final authNotifier = _AuthStateNotifier();
  ref.onDispose(authNotifier.dispose);

  return GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/',
    debugLogDiagnostics: false,
    refreshListenable: authNotifier,
    redirect: (context, state) async {
      final location = state.matchedLocation;

      // Invitation link (ellimate://join?code=…): remember the code, then
      // sign in first if needed. The join screen always asks to confirm.
      if (location == '/join') {
        final code = state.uri.queryParameters['code'];
        if (code != null && code.trim().isNotEmpty) {
          await PendingInvite.set(code);
        }
        return Supabase.instance.client.auth.currentUser != null
            ? '/apartment/join'
            : '/welcome';
      }

      // A user is only considered authenticated when they have an active
      // session (i.e. email has been confirmed and a JWT exists).
      final currentUser = Supabase.instance.client.auth.currentUser;
      final isAuthenticated = currentUser != null;

      // Special handling for recovery password reset:
      // - If not authenticated, block access to set-new-password
      // - If authenticated (recovery session active), allow user to stay on this screen
      if (location == '/set-new-password') {
        if (!isAuthenticated) {
          return '/login';
        }
        return null;
      }

      // While a recovery session is active the only place to go is the
      // set-new-password screen (otherwise the router would treat the user
      // as logged in and send them to /home without changing the password).
      if (isAuthenticated && authNotifier.passwordRecoveryInProgress) {
        return '/set-new-password';
      }

      // First time in the app on this phone: introduce the permissions
      if (isAuthenticated &&
          location == '/home' &&
          !PermissionOnboarding.done) {
        return '/permissions';
      }

      // Public routes that don't need auth
      final publicRoutes = [
        '/welcome',
        '/login',
        '/register',
        '/forgot-password',
        '/verify-otp',
        '/verify-recovery-otp',
        '/',
      ];
      final isPublicRoute = publicRoutes.contains(location);

      if (!isAuthenticated && !isPublicRoute) {
        return '/welcome';
      }

      if (isAuthenticated && isPublicRoute && location != '/') {
        if (PendingInvite.code != null) return '/apartment/join';
        // Check apartment membership
        try {
          final membership = await ref
              .read(apartmentRepositoryProvider)
              .fetchCurrentMembership(currentUser.id);
          return membership != null ? '/home' : '/apartment/setup';
        } catch (_) {
          // Offline / server error: Home shows a retry state.
          return '/home';
        }
      }

      return null;
    },
    routes: [
      // Splash
      GoRoute(
        path: '/',
        builder: (context, state) => const SplashScreen(),
      ),

      // Auth
      GoRoute(
        path: '/welcome',
        builder: (context, state) => const WelcomeScreen(),
      ),
      GoRoute(
        path: '/login',
        builder: (context, state) {
          String? email = state.uri.queryParameters['email'];
          String? message = state.uri.queryParameters['message'];
          if (state.extra is Map) {
            final map = state.extra as Map;
            email = map['email'] as String? ?? email;
            message = map['message'] as String? ?? message;
          } else if (state.extra is String) {
            email = state.extra as String;
          }
          return LoginScreen(
            initialEmail: email,
            initialMessage: message,
          );
        },
      ),
      GoRoute(
        path: '/register',
        builder: (context, state) => const RegisterScreen(),
      ),
      GoRoute(
        path: '/forgot-password',
        builder: (context, state) => const ForgotPasswordScreen(),
      ),
      GoRoute(
        path: '/verify-otp',
        builder: (context, state) {
          final email = state.extra as String? ??
              state.uri.queryParameters['email'] ??
              '';
          return VerifyOtpScreen(email: email);
        },
      ),
      GoRoute(
        path: '/verify-recovery-otp',
        builder: (context, state) {
          final email = state.extra as String? ??
              state.uri.queryParameters['email'] ??
              '';
          return VerifyRecoveryOtpScreen(email: email);
        },
      ),
      GoRoute(
        path: '/set-new-password',
        builder: (context, state) => const SetNewPasswordScreen(),
      ),

      // Apartment setup
      GoRoute(
        path: '/apartment/setup',
        builder: (context, state) => const ApartmentSetupScreen(),
      ),
      GoRoute(
        path: '/apartment/create',
        builder: (context, state) => const CreateApartmentScreen(),
      ),
      GoRoute(
        path: '/apartment/join',
        builder: (context, state) => JoinApartmentScreen(
          initialCode: state.uri.queryParameters['code'],
        ),
      ),
      // Target of invitation links; the redirect above handles it.
      GoRoute(
        path: '/permissions',
        builder: (context, state) => const PermissionsScreen(),
      ),
      GoRoute(
        path: '/join',
        builder: (context, state) => const SplashScreen(),
      ),

      // Main shell with bottom nav
      ShellRoute(
        navigatorKey: _shellNavigatorKey,
        builder: (context, state, child) => MainShell(child: child),
        routes: [
          GoRoute(
            path: '/home',
            builder: (context, state) => const HomeScreen(),
          ),
          GoRoute(
            path: '/laundry',
            builder: (context, state) => const LaundryScreen(),
            routes: [
              GoRoute(
                path: 'book',
                parentNavigatorKey: _rootNavigatorKey,
                builder: (context, state) => const BookLaundryScreen(),
              ),
              GoRoute(
                path: 'history',
                parentNavigatorKey: _rootNavigatorKey,
                builder: (context, state) => const LaundryHistoryScreen(),
              ),
            ],
          ),
          GoRoute(
            path: '/chat',
            builder: (context, state) => const ChatScreen(),
          ),
          GoRoute(
            path: '/meetings',
            builder: (context, state) => const MeetingsScreen(),
            routes: [
              GoRoute(
                path: 'new',
                parentNavigatorKey: _rootNavigatorKey,
                builder: (context, state) => MeetingFormScreen(
                  instant: state.uri.queryParameters['instant'] == '1',
                ),
              ),
              GoRoute(
                path: ':id',
                parentNavigatorKey: _rootNavigatorKey,
                builder: (context, state) =>
                    MeetingDetailScreen(meetingId: state.pathParameters['id']!),
                routes: [
                  GoRoute(
                    path: 'edit',
                    parentNavigatorKey: _rootNavigatorKey,
                    builder: (context, state) => MeetingEditLoader(
                      meetingId: state.pathParameters['id']!,
                      initial: state.extra is Meeting ? state.extra as Meeting : null,
                    ),
                  ),
                  GoRoute(
                    path: 'room',
                    parentNavigatorKey: _rootNavigatorKey,
                    builder: (context, state) =>
                        MeetingRoomScreen(meetingId: state.pathParameters['id']!),
                  ),
                ],
              ),
            ],
          ),
          GoRoute(
            path: '/updates',
            builder: (context, state) => const UpdatesScreen(),
            routes: [
              GoRoute(
                path: 'create',
                parentNavigatorKey: _rootNavigatorKey,
                builder: (context, state) => const CreateUpdateScreen(),
              ),
            ],
          ),
          GoRoute(
            path: '/profile',
            builder: (context, state) => const ProfileScreen(),
          ),
        ],
      ),

      // Roommates (outside shell - accessed from home)
      GoRoute(
        path: '/roommates',
        builder: (context, state) => const RoommatesScreen(),
        routes: [
          // Admin-only roommate profile (the server enforces it)
          GoRoute(
            path: ':userId',
            builder: (context, state) => RoommateProfileScreen(
              userId: state.pathParameters['userId']!,
            ),
          ),
        ],
      ),

      // Chores (outside shell - accessed from home)
      GoRoute(
        path: '/chores',
        builder: (context, state) => const ChoresScreen(),
        routes: [
          GoRoute(
            path: 'new',
            builder: (context, state) => const ChoreFormScreen(),
          ),
          GoRoute(
            path: 'edit',
            // Without the chore (e.g. after a page reload) go back to the list
            redirect: (context, state) =>
                state.extra is Chore ? null : '/chores',
            builder: (context, state) =>
                ChoreFormScreen(chore: state.extra as Chore),
          ),
        ],
      ),

      // Shared expenses (outside shell - accessed from home)
      GoRoute(
        path: '/expenses',
        builder: (context, state) => const ExpensesScreen(),
        routes: [
          GoRoute(
            path: 'new',
            builder: (context, state) => const ExpenseFormScreen(),
          ),
          GoRoute(
            path: ':id',
            builder: (context, state) =>
                ExpenseDetailsScreen(expenseId: state.pathParameters['id']!),
            routes: [
              GoRoute(
                path: 'edit',
                // Without the expense (e.g. after a reload) show its details
                redirect: (context, state) => state.extra is Expense
                    ? null
                    : '/expenses/${state.pathParameters['id']}',
                builder: (context, state) =>
                    ExpenseFormScreen(expense: state.extra as Expense),
              ),
            ],
          ),
        ],
      ),

      // Polls (outside shell - accessed from home and notifications)
      GoRoute(
        path: '/polls',
        builder: (context, state) => const PollsScreen(),
        routes: [
          GoRoute(
            path: 'new',
            builder: (context, state) => const PollFormScreen(),
          ),
          GoRoute(
            path: ':id',
            builder: (context, state) =>
                PollDetailScreen(pollId: state.pathParameters['id']!),
            routes: [
              GoRoute(
                path: 'edit',
                builder: (context, state) =>
                    PollFormScreen(pollId: state.pathParameters['id']!),
              ),
            ],
          ),
        ],
      ),

      // Notifications
      GoRoute(
        path: '/notifications',
        builder: (context, state) => const NotificationsScreen(),
      ),

      // Settings pages. All of them are listed on Profile; there is no
      // separate settings page, so /settings itself opens Profile.
      GoRoute(
        path: '/settings',
        redirect: (context, state) =>
            state.uri.path == '/settings' ? '/profile' : null,
        routes: [
          GoRoute(
            path: 'account',
            builder: (context, state) => const AccountDetailsScreen(),
          ),
          GoRoute(
            path: 'notifications',
            builder: (context, state) => const NotificationsSettingsScreen(),
          ),
          GoRoute(
            path: 'apartment',
            builder: (context, state) => const ApartmentSettingsScreen(),
            routes: [
              GoRoute(
                path: 'activity',
                builder: (context, state) => const ActivityScreen(),
              ),
            ],
          ),
          GoRoute(
            path: 'privacy',
            builder: (context, state) => const PrivacyScreen(),
          ),
          GoRoute(
            path: 'app-lock',
            builder: (context, state) => const AppLockSettingsScreen(),
          ),
          GoRoute(
            path: 'help',
            builder: (context, state) => const HelpSupportScreen(),
            routes: [
              GoRoute(
                path: 'request',
                builder: (context, state) => const SupportRequestScreen(),
              ),
            ],
          ),
          GoRoute(
            path: 'about',
            builder: (context, state) => const AboutScreen(),
          ),
        ],
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Text('Page not found: ${state.error}'),
      ),
    ),
  );
});
