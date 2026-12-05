import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ellimate/features/auth/presentation/verify_otp_screen.dart';
import 'package:ellimate/core/services/providers.dart';
import 'package:ellimate/features/auth/data/auth_repository.dart';
import 'package:ellimate/features/apartment/data/apartment_repository.dart';
import 'package:ellimate/core/errors/app_exception.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;

class FakeAuthRepository implements AuthRepository {
  String? lastVerifiedEmail;
  String? lastVerifiedToken;
  String? lastResentEmail;
  bool shouldFailVerify = false;
  String failureCode = 'invalid_otp';
  String failureMessage = 'Invalid verification code.';

  @override
  supa.User? get currentUser => null;

  @override
  supa.Session? get currentSession => null;

  @override
  Stream<supa.AuthState> get authStateChanges => const Stream.empty();

  @override
  Future<supa.AuthResponse> verifyEmailOtp({
    required String email,
    required String token,
  }) async {
    lastVerifiedEmail = email;
    lastVerifiedToken = token;

    if (shouldFailVerify) {
      throw AppAuthException(
        message: failureMessage,
        code: failureCode,
      );
    }

    return supa.AuthResponse();
  }

  @override
  Future<void> resendEmailOtp({required String email}) async {
    lastResentEmail = email;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeApartmentRepository implements ApartmentRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('VerifyOtpScreen Widget Tests', () {
    late FakeAuthRepository fakeAuthRepository;
    late FakeApartmentRepository fakeApartmentRepository;

    setUp(() {
      fakeAuthRepository = FakeAuthRepository();
      fakeApartmentRepository = FakeApartmentRepository();
    });

    Widget createTestWidget({String email = 'test@example.com'}) {
      return ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(fakeAuthRepository),
          apartmentRepositoryProvider
              .overrideWithValue(fakeApartmentRepository),
        ],
        child: MaterialApp(
          home: VerifyOtpScreen(email: email),
        ),
      );
    }

    testWidgets('Renders VerifyOtpScreen with email and 6-digit cells',
        (tester) async {
      await tester.pumpWidget(createTestWidget(email: 'resident@ellimate.app'));

      expect(find.text('Verify your\nemail'), findsOneWidget);
      expect(find.text('resident@ellimate.app'), findsOneWidget);
      expect(find.text('Verify Code'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('Entering 6 digits updates display and enables verification',
        (tester) async {
      await tester.pumpWidget(createTestWidget(email: 'resident@ellimate.app'));

      final textField = find.byType(TextField);
      await tester.enterText(textField, '123456');
      await tester.pumpAndSettle();

      expect(fakeAuthRepository.lastVerifiedEmail,
          equals('resident@ellimate.app'));
      expect(fakeAuthRepository.lastVerifiedToken, equals('123456'));
    });

    testWidgets(
        'Displays error message when verification fails with invalid code',
        (tester) async {
      fakeAuthRepository.shouldFailVerify = true;
      fakeAuthRepository.failureMessage =
          'Invalid verification code. Please check your code and try again.';

      await tester.pumpWidget(createTestWidget(email: 'resident@ellimate.app'));

      final textField = find.byType(TextField);
      await tester.enterText(textField, '999999');
      await tester.pumpAndSettle();

      expect(
          find.text(
              'Invalid verification code. Please check your code and try again.'),
          findsOneWidget);
    });

    testWidgets(
        'Displays error message when verification fails with expired code',
        (tester) async {
      fakeAuthRepository.shouldFailVerify = true;
      fakeAuthRepository.failureMessage =
          'Verification code has expired. Please request a new code.';
      fakeAuthRepository.failureCode = 'otp_expired';

      await tester.pumpWidget(createTestWidget(email: 'resident@ellimate.app'));

      final textField = find.byType(TextField);
      await tester.enterText(textField, '000000');
      await tester.pumpAndSettle();

      expect(
          find.text(
              'Verification code has expired. Please request a new code.'),
          findsOneWidget);
    });

    testWidgets('Resend button invokes resendEmailOtp when cooldown expires',
        (tester) async {
      await tester.pumpWidget(createTestWidget(email: 'resident@ellimate.app'));

      // Fast forward past the 60s cooldown
      await tester.pump(const Duration(seconds: 61));

      expect(find.text('Resend Code'), findsOneWidget);
      await tester.tap(find.text('Resend Code'));
      await tester.pumpAndSettle();

      expect(
          fakeAuthRepository.lastResentEmail, equals('resident@ellimate.app'));
      expect(find.text('A new 6-digit verification code has been sent.'),
          findsOneWidget);
    });
  });
}
