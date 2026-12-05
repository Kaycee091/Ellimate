import 'package:ellimate/core/errors/app_exception.dart';
import 'package:ellimate/core/services/providers.dart';
import 'package:ellimate/features/auth/data/auth_repository.dart';
import 'package:ellimate/features/auth/presentation/login_screen.dart';
import 'package:ellimate/features/auth/presentation/register_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;

class _FakeAuthRepository extends AuthRepository {
  _FakeAuthRepository(this.onSignUp)
      : super(
          supa.SupabaseClient(
            'https://example.supabase.co',
            'anon',
            authOptions: const supa.AuthClientOptions(autoRefreshToken: false),
          ),
        );

  final Future<supa.User> Function(String email, String password, String name)
      onSignUp;

  @override
  Future<supa.User> signUp({
    required String email,
    required String password,
    required String name,
  }) {
    return onSignUp(email, password, name);
  }
}

Widget _buildRouterApp(AuthRepository authRepo) {
  final router = GoRouter(
    initialLocation: '/register',
    routes: [
      GoRoute(
        path: '/register',
        builder: (context, state) => const RegisterScreen(),
      ),
      GoRoute(
        path: '/login',
        builder: (context, state) {
          String? email;
          String? message;
          if (state.extra is Map) {
            final map = state.extra as Map;
            email = map['email'] as String?;
            message = map['message'] as String?;
          }
          return LoginScreen(
            initialEmail: email,
            initialMessage: message,
          );
        },
      ),
      GoRoute(
        path: '/forgot-password',
        builder: (context, state) =>
            const Scaffold(body: Text('Forgot Password Screen')),
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      authRepositoryProvider.overrideWithValue(authRepo),
    ],
    child: MaterialApp.router(
      routerConfig: router,
    ),
  );
}

void main() {
  group('Existing Account Registration Handling', () {
    testWidgets(
      'redirects to Login with email and message when account already exists',
      (tester) async {
        final fakeRepo = _FakeAuthRepository((_, __, ___) async {
          throw const AppAuthException(
            message:
                'An account with this email already exists. Please log in instead.',
            code: 'email_exists',
          );
        });

        await tester.pumpWidget(_buildRouterApp(fakeRepo));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextFormField).at(0), 'Jane Doe');
        await tester.enterText(
            find.byType(TextFormField).at(1), 'existing@example.com');
        await tester.enterText(find.byType(TextFormField).at(2), 'Password123');

        await tester.ensureVisible(find.text('Create Account'));
        await tester.tap(find.text('Create Account'));
        await tester.pumpAndSettle();

        // Should have redirected to LoginScreen
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(
          find.text(
              'An account with this email already exists. Please log in instead.'),
          findsOneWidget,
        );
        // Email should be pre-filled in LoginScreen
        expect(find.text('existing@example.com'), findsOneWidget);
        // Forgot password option should be visible
        expect(find.text('Forgot password?'), findsOneWidget);
      },
    );

    testWidgets(
      'stays on RegisterScreen on unrelated network error',
      (tester) async {
        final fakeRepo = _FakeAuthRepository((_, __, ___) async {
          throw const AppAuthException(
            message: AuthRepository.networkErrorMessage,
            code: 'network_error',
          );
        });

        await tester.pumpWidget(_buildRouterApp(fakeRepo));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextFormField).at(0), 'Jane Doe');
        await tester.enterText(
            find.byType(TextFormField).at(1), 'jane@example.com');
        await tester.enterText(find.byType(TextFormField).at(2), 'Password123');

        await tester.ensureVisible(find.text('Create Account'));
        await tester.tap(find.text('Create Account'));
        await tester.pumpAndSettle();

        // Must stay on RegisterScreen, NOT redirect to LoginScreen
        expect(find.byType(RegisterScreen), findsOneWidget);
        expect(find.byType(LoginScreen), findsNothing);
        expect(find.text(AuthRepository.networkErrorMessage), findsOneWidget);
      },
    );
  });
}
