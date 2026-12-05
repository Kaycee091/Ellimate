import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ellimate/features/auth/presentation/forgot_password_screen.dart';
import 'package:ellimate/features/auth/presentation/verify_recovery_otp_screen.dart';
import 'package:ellimate/features/auth/presentation/set_new_password_screen.dart';
import 'package:ellimate/core/services/providers.dart';
import 'package:ellimate/features/auth/data/auth_repository.dart';
import 'package:ellimate/features/apartment/data/apartment_repository.dart';
import 'package:ellimate/core/errors/app_exception.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;

class FakeRecoveryAuthRepository implements AuthRepository {
  String? lastResetEmail;
  String? lastVerifiedEmail;
  String? lastVerifiedToken;
  String? lastResentEmail;
  String? lastUpdatedPassword;
  bool shouldFailReset = false;
  bool shouldFailVerify = false;
  bool shouldFailUpdate = false;
  String failureCode = 'invalid_otp';
  String failureMessage = 'Invalid recovery code.';
  bool isUserAuthenticated = false;
  bool signedOut = false;

  @override
  supa.User? get currentUser => isUserAuthenticated
      ? const supa.User(
          id: 'test-user-id',
          appMetadata: {},
          userMetadata: {},
          aud: 'authenticated',
          createdAt: '2026-01-01',
        )
      : null;

  @override
  supa.Session? get currentSession => isUserAuthenticated
      ? supa.Session(
          accessToken: 'fake-token',
          tokenType: 'bearer',
          user: const supa.User(
            id: 'test-user-id',
            appMetadata: {},
            userMetadata: {},
            aud: 'authenticated',
            createdAt: '2026-01-01',
          ),
        )
      : null;

  @override
  Stream<supa.AuthState> get authStateChanges => const Stream.empty();

  @override
  Future<void> sendPasswordResetEmail(String email) async {
    lastResetEmail = email;
    if (shouldFailReset) {
      throw AppAuthException(message: failureMessage, code: failureCode);
    }
  }

  @override
  Future<supa.AuthResponse> verifyRecoveryOtp({
    required String email,
    required String token,
  }) async {
    lastVerifiedEmail = email;
    lastVerifiedToken = token;

    if (shouldFailVerify) {
      throw AppAuthException(message: failureMessage, code: failureCode);
    }

    isUserAuthenticated = true;
    return supa.AuthResponse();
  }

  @override
  Future<void> resendRecoveryOtp({required String email}) async {
    lastResentEmail = email;
  }

  @override
  Future<void> updatePassword(String newPassword) async {
    lastUpdatedPassword = newPassword;
    if (shouldFailUpdate) {
      throw AppAuthException(message: failureMessage, code: failureCode);
    }
  }

  @override
  Future<void> signOut() async {
    signedOut = true;
    isUserAuthenticated = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeApartmentRepository implements ApartmentRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Forgot Password Flow Tests', () {
    late FakeRecoveryAuthRepository fakeAuth;
    late FakeApartmentRepository fakeApartment;

    setUp(() {
      fakeAuth = FakeRecoveryAuthRepository();
      fakeApartment = FakeApartmentRepository();
    });

    Widget wrap(Widget child) {
      return ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(fakeAuth),
          apartmentRepositoryProvider.overrideWithValue(fakeApartment),
        ],
        child: MaterialApp(
          home: child,
        ),
      );
    }

    testWidgets('ForgotPasswordScreen renders and validates email format',
        (tester) async {
      await tester.pumpWidget(wrap(const ForgotPasswordScreen()));

      expect(find.text('Forgot your password?'), findsOneWidget);
      expect(find.text('Send Recovery Code'), findsOneWidget);

      // Attempt empty submission
      await tester.tap(find.text('Send Recovery Code'));
      await tester.pumpAndSettle();
      expect(find.text('Email is required'), findsOneWidget);

      // Attempt invalid email
      final emailField = find.byType(TextFormField);
      await tester.enterText(emailField, 'not-an-email');
      await tester.tap(find.text('Send Recovery Code'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid email address'), findsOneWidget);

      // Submit valid email (generic request works identically for registered or unregistered email)
      await tester.enterText(emailField, 'resident@ellimate.app');
      await tester.tap(find.text('Send Recovery Code'));
      await tester.pumpAndSettle();

      expect(fakeAuth.lastResetEmail, equals('resident@ellimate.app'));
    });

    testWidgets('VerifyRecoveryOtpScreen displays email and accepts 6 digits',
        (tester) async {
      await tester.pumpWidget(
          wrap(const VerifyRecoveryOtpScreen(email: 'resident@ellimate.app')));

      expect(find.text('Enter recovery\ncode'), findsOneWidget);
      expect(find.text('resident@ellimate.app'), findsOneWidget);
      expect(find.text('Verify Code'), findsOneWidget);

      // Enter 6-digit recovery OTP
      final input = find.byType(TextField);
      await tester.enterText(input, '654321');
      await tester.pumpAndSettle();

      expect(fakeAuth.lastVerifiedEmail, equals('resident@ellimate.app'));
      expect(fakeAuth.lastVerifiedToken, equals('654321'));
    });

    testWidgets('VerifyRecoveryOtpScreen rejects incorrect OTP code',
        (tester) async {
      fakeAuth.shouldFailVerify = true;
      fakeAuth.failureMessage =
          'Invalid recovery code. Please check your code and try again.';
      fakeAuth.failureCode = 'invalid_otp';

      await tester.pumpWidget(
          wrap(const VerifyRecoveryOtpScreen(email: 'resident@ellimate.app')));

      final input = find.byType(TextField);
      await tester.enterText(input, '000000');
      await tester.pumpAndSettle();

      expect(
          find.text(
              'Invalid recovery code. Please check your code and try again.'),
          findsOneWidget);
    });

    testWidgets('VerifyRecoveryOtpScreen rejects expired OTP code',
        (tester) async {
      fakeAuth.shouldFailVerify = true;
      fakeAuth.failureMessage =
          'Recovery code has expired. Please request a new code.';
      fakeAuth.failureCode = 'otp_expired';

      await tester.pumpWidget(
          wrap(const VerifyRecoveryOtpScreen(email: 'resident@ellimate.app')));

      final input = find.byType(TextField);
      await tester.enterText(input, '111111');
      await tester.pumpAndSettle();

      expect(find.text('Recovery code has expired. Please request a new code.'),
          findsOneWidget);
    });

    testWidgets(
        'VerifyRecoveryOtpScreen resend cooldown timer and resend trigger',
        (tester) async {
      await tester.pumpWidget(
          wrap(const VerifyRecoveryOtpScreen(email: 'resident@ellimate.app')));

      // Fast forward 61 seconds
      await tester.pump(const Duration(seconds: 61));

      expect(find.text('Resend Code'), findsOneWidget);
      await tester.tap(find.text('Resend Code'));
      await tester.pumpAndSettle();

      expect(fakeAuth.lastResentEmail, equals('resident@ellimate.app'));
      expect(find.text('A new 6-digit recovery code has been sent.'),
          findsOneWidget);
    });

    testWidgets(
        'SetNewPasswordScreen validates password length and matching passwords',
        (tester) async {
      fakeAuth.isUserAuthenticated = true;
      await tester.pumpWidget(wrap(const SetNewPasswordScreen()));

      expect(find.text('Set new\npassword'), findsOneWidget);
      expect(find.text('Save New Password'), findsOneWidget);

      final fields = find.byType(TextFormField);
      expect(fields, findsNWidgets(2));

      // Test short password
      await tester.enterText(fields.at(0), 'short');
      await tester.enterText(fields.at(1), 'short');
      await tester.tap(find.text('Save New Password'));
      await tester.pumpAndSettle();
      expect(
          find.text('Password must be at least 8 characters'), findsOneWidget);

      // Test mismatched passwords
      await tester.enterText(fields.at(0), 'Password123!');
      await tester.enterText(fields.at(1), 'DifferentPassword123!');
      await tester.tap(find.text('Save New Password'));
      await tester.pumpAndSettle();
      expect(find.text('Passwords do not match'), findsOneWidget);

      // Test successful password update
      await tester.enterText(fields.at(1), 'Password123!');
      await tester.tap(find.text('Save New Password'));
      await tester.pumpAndSettle();

      expect(fakeAuth.lastUpdatedPassword, equals('Password123!'));
      expect(fakeAuth.signedOut, isTrue);
    });
  });
}
