import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;
import '../../../core/errors/app_exception.dart';
import '../../../core/services/notification_service.dart';
import '../../../shared/models/user_profile.dart';

class AuthRepository {
  AuthRepository(this._supabase);

  final supa.SupabaseClient _supabase;

  static const networkErrorMessage =
      "Can't reach the ElliMate server. Check your internet connection. "
      "If you use Brave or an ad blocker, turn off its shields/blocking for "
      "this site and try again.";

  /// Turns "couldn't reach the server" failures (offline, DNS, or a browser
  /// extension blocking the request) into one clear, friendly error.
  static void _throwIfNetworkError(Object e) {
    final msg = e.toString().toLowerCase();
    if (e is supa.AuthRetryableFetchException ||
        msg.contains('failed to fetch') ||
        msg.contains('clientexception') ||
        msg.contains('socketexception') ||
        msg.contains('failed host lookup') ||
        msg.contains('xmlhttprequest') ||
        msg.contains('connection refused') ||
        msg.contains('network is unreachable')) {
      throw const AppAuthException(
        message: networkErrorMessage,
        code: 'network_error',
      );
    }
  }

  supa.User? get currentUser => _supabase.auth.currentUser;
  supa.Session? get currentSession => _supabase.auth.currentSession;

  Stream<supa.AuthState> get authStateChanges =>
      _supabase.auth.onAuthStateChange;

  Future<supa.User> signUp({
    required String email,
    required String password,
    required String name,
  }) async {
    try {
      final response = await _supabase.auth.signUp(
        email: email.trim(),
        password: password,
        data: {'name': name.trim()},
      );

      if (response.user == null) {
        throw const AppAuthException(
          message: 'Unable to create your account. Please try again.',
        );
      }

      // When email confirmation is enabled, Supabase returns a user with an
      // empty identities list (and no session) if the email already belongs
      // to a confirmed account, rather than throwing an error.
      final identities = response.user!.identities;
      if (identities != null && identities.isEmpty) {
        throw const AppAuthException(
          message:
              'An account with this email already exists. Please log in instead.',
          code: 'email_exists',
        );
      }

      return response.user!;
    } on AppAuthException {
      rethrow;
    } on supa.AuthException catch (e) {
      _throwIfNetworkError(e);
      final msg = e.message.toLowerCase();
      final errCode = (e.code ?? '').toLowerCase();
      debugPrint(
          '[ElliMate Auth] signUp AuthException: status=${e.statusCode}, code=${e.code}, msg=${e.message}');

      if (errCode == 'user_already_exists' ||
          errCode == 'email_exists' ||
          msg.contains('already registered') ||
          msg.contains('email already') ||
          msg.contains('user already exists')) {
        throw const AppAuthException(
          message:
              'An account with this email already exists. Please log in instead.',
          code: 'email_exists',
        );
      } else if (msg.contains('error sending confirmation email') ||
          msg.contains('unexpected_failure') ||
          (e.statusCode == '500' && msg.contains('confirmation email'))) {
        throw const AppAuthException(
          message:
              'Unable to send confirmation email. The email delivery service failed. Please check the Supabase Brevo SMTP configuration.',
          code: 'email_send_failed',
        );
      } else if (msg.contains('invalid email') ||
          msg.contains('email address is invalid') ||
          msg.contains('unable to validate email')) {
        throw const AppAuthException(
          message: 'Please enter a valid email address.',
          code: 'invalid_email',
        );
      } else if (msg.contains('rate limit') ||
          msg.contains('over_email_send_rate_limit') ||
          msg.contains('too many requests')) {
        throw const AppAuthException(
          message:
              'Too many signup attempts. Please wait a few minutes before trying again.',
          code: 'rate_limit',
        );
      } else if (msg.contains('network') ||
          msg.contains('connection') ||
          msg.contains('socket') ||
          msg.contains('failed host lookup')) {
        throw const AppAuthException(
          message:
              'Unable to connect to the authentication server. Please check your internet connection.',
          code: 'network_error',
        );
      }
      throw AppAuthException(
        message: e.message,
        code: e.statusCode,
        originalError: e,
      );
    } catch (e) {
      _throwIfNetworkError(e);
      debugPrint('[ElliMate Auth] signUp Unexpected Exception: $e');
      if (e.toString().toLowerCase().contains('socket') ||
          e.toString().toLowerCase().contains('connection') ||
          e.toString().toLowerCase().contains('failed host lookup')) {
        throw const AppAuthException(
          message: 'Unable to connect. Please check your internet connection.',
          code: 'network_error',
        );
      }
      throw AppAuthException(
        message: 'Unable to create your account. Please try again.',
        originalError: e,
      );
    }
  }

  Future<supa.User> signIn({
    required String email,
    required String password,
  }) async {
    try {
      final response = await _supabase.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      );

      if (response.user == null) {
        throw const AppAuthException(
          message: 'Invalid email or password.',
          code: 'invalid_credentials',
        );
      }

      return response.user!;
    } on AppAuthException {
      rethrow;
    } on supa.AuthException catch (e) {
      _throwIfNetworkError(e);
      // Suspended by an ElliMate administrator (Auth refuses banned users).
      if (e.code == 'user_banned' || e.message.toLowerCase().contains('banned')) {
        throw const AppAuthException(
          message: accountSuspendedMessage,
          code: 'account_suspended',
        );
      }
      if (e.message.toLowerCase().contains('invalid') ||
          e.message.toLowerCase().contains('credentials')) {
        throw const AppAuthException(
          message: 'Invalid email or password.',
          code: 'invalid_credentials',
        );
      }
      if (e.message.toLowerCase().contains('email not confirmed')) {
        throw const AppAuthException(
          message: 'Your email address has not been confirmed yet.',
          code: 'email_not_confirmed',
        );
      }
      throw AppAuthException(
        message: e.message,
        code: e.statusCode,
        originalError: e,
      );
    } catch (e) {
      _throwIfNetworkError(e);
      throw AppAuthException(
        message: 'Unable to log in. Please try again.',
        originalError: e,
      );
    }
  }

  Future<supa.AuthResponse> verifyEmailOtp({
    required String email,
    required String token,
  }) async {
    try {
      final response = await _supabase.auth.verifyOTP(
        email: email.trim(),
        token: token.trim(),
        type: supa.OtpType.signup,
      );

      if (response.user == null) {
        throw const AppAuthException(
          message: 'Invalid or expired verification code. Please try again.',
          code: 'invalid_otp',
        );
      }

      return response;
    } on AppAuthException {
      rethrow;
    } on supa.AuthException catch (e) {
      _throwIfNetworkError(e);
      final msg = e.message.toLowerCase();
      debugPrint(
          '[ElliMate Auth] verifyEmailOtp AuthException: status=${e.statusCode}, code=${e.code}, msg=${e.message}');

      if (msg.contains('expired') || msg.contains('token has expired')) {
        throw const AppAuthException(
          message: 'Verification code has expired. Please request a new code.',
          code: 'otp_expired',
        );
      } else if (msg.contains('invalid') ||
          msg.contains('token is invalid') ||
          msg.contains('incorrect') ||
          msg.contains('token has expired or is invalid')) {
        throw const AppAuthException(
          message:
              'Invalid verification code. Please check your code and try again.',
          code: 'invalid_otp',
        );
      } else if (msg.contains('rate') || msg.contains('too many requests')) {
        throw const AppAuthException(
          message:
              'Too many incorrect attempts. Please wait a moment before trying again.',
          code: 'rate_limit',
        );
      } else if (msg.contains('network') ||
          msg.contains('connection') ||
          msg.contains('socket')) {
        throw const AppAuthException(
          message:
              'Unable to connect to the authentication server. Please check your internet connection.',
          code: 'network_error',
        );
      }
      throw AppAuthException(
        message: e.message,
        code: e.statusCode,
        originalError: e,
      );
    } catch (e) {
      _throwIfNetworkError(e);
      debugPrint('[ElliMate Auth] verifyEmailOtp Unexpected Exception: $e');
      throw const AppAuthException(
        message:
            'Unable to verify code. Please check your internet connection.',
        code: 'network_error',
      );
    }
  }

  Future<void> resendEmailOtp({
    required String email,
  }) async {
    try {
      await _supabase.auth.resend(
        email: email.trim(),
        type: supa.OtpType.signup,
      );
    } on supa.AuthException catch (e) {
      _throwIfNetworkError(e);
      final msg = e.message.toLowerCase();
      debugPrint(
          '[ElliMate Auth] resendEmailOtp AuthException: status=${e.statusCode}, code=${e.code}, msg=${e.message}');

      if (msg.contains('rate') ||
          msg.contains('too many requests') ||
          msg.contains('seconds') ||
          msg.contains('over_email_send_rate_limit')) {
        throw const AppAuthException(
          message: 'Please wait a moment before requesting another code.',
          code: 'rate_limit',
        );
      } else if (msg.contains('not found') || msg.contains('user not found')) {
        throw const AppAuthException(
          message:
              'No pending registration found for this email. Please register first.',
          code: 'user_not_found',
        );
      } else if (msg.contains('error sending confirmation email') ||
          msg.contains('unexpected_failure') ||
          (e.statusCode == '500' && msg.contains('confirmation email'))) {
        throw const AppAuthException(
          message:
              'Unable to send verification email. The email delivery service failed. Please check the Supabase Brevo SMTP configuration.',
          code: 'email_send_failed',
        );
      }
      throw AppAuthException(
        message: e.message,
        code: e.statusCode,
        originalError: e,
      );
    } catch (e) {
      _throwIfNetworkError(e);
      debugPrint('[ElliMate Auth] resendEmailOtp Unexpected Exception: $e');
      throw const AppAuthException(
        message:
            'Unable to resend verification code. Please check your internet connection.',
        code: 'network_error',
      );
    }
  }

  Future<void> signOut() async {
    // Stop push notifications for this device before the session goes away
    // (RLS needs the session to delete the row).
    final token = NotificationService.currentFcmToken;
    final userId = currentUser?.id;
    if (token != null && userId != null) {
      try {
        await _supabase
            .from('device_tokens')
            .delete()
            .eq('user_id', userId)
            .eq('token', token);
      } catch (e) {
        debugPrint('[ElliMate Auth] Could not remove device token: $e');
      } finally {
        NotificationService.currentFcmToken = null;
      }
    }

    try {
      await _supabase.auth.signOut();
    } catch (e) {
      throw AppAuthException(
        message: 'Unable to log out. Please try again.',
        originalError: e,
      );
    }
  }

  Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _supabase.auth.resetPasswordForEmail(email.trim());
    } on supa.AuthException catch (e) {
      _throwIfNetworkError(e);
      final msg = e.message.toLowerCase();
      debugPrint(
          '[ElliMate Auth] sendPasswordResetEmail AuthException: status=${e.statusCode}, code=${e.code}, msg=${e.message}');

      if (msg.contains('rate') ||
          msg.contains('too many requests') ||
          msg.contains('seconds') ||
          msg.contains('over_email_send_rate_limit')) {
        throw const AppAuthException(
          message:
              'Please wait a moment before requesting another password reset.',
          code: 'rate_limit',
        );
      } else if (msg.contains('error sending confirmation email') ||
          msg.contains('unexpected_failure') ||
          (e.statusCode == '500' && msg.contains('email'))) {
        throw const AppAuthException(
          message:
              'Unable to send recovery email. The email delivery service failed. Please check your Brevo SMTP configuration.',
          code: 'email_send_failed',
        );
      } else if (msg.contains('network') ||
          msg.contains('connection') ||
          msg.contains('socket')) {
        throw const AppAuthException(
          message:
              'Unable to connect to the authentication server. Please check your internet connection.',
          code: 'network_error',
        );
      }
      throw AppAuthException(
        message: e.message,
        code: e.statusCode,
        originalError: e,
      );
    } catch (e) {
      _throwIfNetworkError(e);
      debugPrint(
          '[ElliMate Auth] sendPasswordResetEmail Unexpected Exception: $e');
      throw const AppAuthException(
        message:
            'Unable to send reset email. Please check your connection and try again.',
        code: 'network_error',
      );
    }
  }

  Future<supa.AuthResponse> verifyRecoveryOtp({
    required String email,
    required String token,
  }) async {
    try {
      final response = await _supabase.auth.verifyOTP(
        email: email.trim(),
        token: token.trim(),
        type: supa.OtpType.recovery,
      );

      if (response.user == null && response.session == null) {
        throw const AppAuthException(
          message: 'Invalid or expired recovery code. Please try again.',
          code: 'invalid_otp',
        );
      }

      return response;
    } on AppAuthException {
      rethrow;
    } on supa.AuthException catch (e) {
      _throwIfNetworkError(e);
      final msg = e.message.toLowerCase();
      debugPrint(
          '[ElliMate Auth] verifyRecoveryOtp AuthException: status=${e.statusCode}, code=${e.code}, msg=${e.message}');

      if (msg.contains('expired') || msg.contains('token has expired')) {
        throw const AppAuthException(
          message: 'Recovery code has expired. Please request a new code.',
          code: 'otp_expired',
        );
      } else if (msg.contains('invalid') ||
          msg.contains('token is invalid') ||
          msg.contains('incorrect') ||
          msg.contains('token has expired or is invalid')) {
        throw const AppAuthException(
          message:
              'Invalid recovery code. Please check your code and try again.',
          code: 'invalid_otp',
        );
      } else if (msg.contains('rate') || msg.contains('too many requests')) {
        throw const AppAuthException(
          message:
              'Too many incorrect attempts. Please wait a moment before trying again.',
          code: 'rate_limit',
        );
      } else if (msg.contains('network') ||
          msg.contains('connection') ||
          msg.contains('socket')) {
        throw const AppAuthException(
          message:
              'Unable to connect to the authentication server. Please check your internet connection.',
          code: 'network_error',
        );
      }
      throw AppAuthException(
        message: e.message,
        code: e.statusCode,
        originalError: e,
      );
    } catch (e) {
      _throwIfNetworkError(e);
      debugPrint('[ElliMate Auth] verifyRecoveryOtp Unexpected Exception: $e');
      throw const AppAuthException(
        message:
            'Unable to verify code. Please check your internet connection.',
        code: 'network_error',
      );
    }
  }

  Future<void> resendRecoveryOtp({
    required String email,
  }) async {
    await sendPasswordResetEmail(email);
  }

  Future<void> updatePassword(String newPassword) async {
    try {
      final user = currentUser;
      final session = currentSession;
      if (user == null || session == null) {
        throw const AppAuthException(
          message:
              'Your recovery session has expired. Please request a new reset code.',
          code: 'session_missing',
        );
      }

      await _supabase.auth.updateUser(
        supa.UserAttributes(password: newPassword),
      );
    } on AppAuthException {
      rethrow;
    } on supa.AuthException catch (e) {
      _throwIfNetworkError(e);
      final msg = e.message.toLowerCase();
      debugPrint(
          '[ElliMate Auth] updatePassword AuthException: status=${e.statusCode}, code=${e.code}, msg=${e.message}');

      if (msg.contains('same') || msg.contains('different from the old')) {
        throw const AppAuthException(
          message: 'New password must be different from your old password.',
          code: 'same_password',
        );
      } else if (msg.contains('weak') ||
          msg.contains('short') ||
          msg.contains('least')) {
        throw const AppAuthException(
          message: 'Password must be at least 8 characters long.',
          code: 'weak_password',
        );
      } else if (msg.contains('network') ||
          msg.contains('connection') ||
          msg.contains('socket')) {
        throw const AppAuthException(
          message:
              'Unable to connect to the authentication server. Please check your internet connection.',
          code: 'network_error',
        );
      }
      throw AppAuthException(
        message: e.message,
        code: e.statusCode,
        originalError: e,
      );
    } catch (e) {
      _throwIfNetworkError(e);
      debugPrint('[ElliMate Auth] updatePassword Unexpected Exception: $e');
      throw const AppAuthException(
        message:
            'Unable to update password. Please check your connection and try again.',
        code: 'network_error',
      );
    }
  }

  Future<UserProfile?> fetchCurrentProfile() async {
    final user = currentUser;
    if (user == null) return null;

    try {
      final data = await _supabase
          .from('profiles')
          .select()
          .eq('id', user.id)
          .maybeSingle();

      if (data == null) return null;
      return UserProfile.fromJson(data);
    } catch (e) {
      return null;
    }
  }

  Future<void> deleteAccount() async {
    final user = currentUser;
    if (user == null) {
      throw const AppAuthException(message: 'Not authenticated.');
    }

    try {
      // RPC handles admin hand-over, data clean-up and auth user removal
      await _supabase.rpc('delete_user_account', params: {'uid': user.id});
    } catch (e) {
      _throwIfNetworkError(e);
      throw AppAuthException(
        message: 'Unable to delete account. Please try again.',
        originalError: e,
      );
    }

    // The account is gone; clear the local session. The server may reject
    // the sign-out call because the user no longer exists — that's fine.
    try {
      await _supabase.auth.signOut(scope: supa.SignOutScope.local);
    } catch (e) {
      debugPrint('[ElliMate Auth] signOut after delete: $e');
    }
  }
}
