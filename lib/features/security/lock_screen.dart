import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../../core/constants/app_constants.dart';
import '../../core/security/app_lock_controller.dart';
import '../../core/security/app_lock_service.dart';
import '../../core/services/notification_service.dart';
import '../../core/services/providers.dart';
import '../../features/auth/domain/auth_providers.dart';
import 'pin_pad.dart';

/// Shows the lock screen over the whole app while it is locked.
class AppLockGate extends ConsumerWidget {
  const AppLockGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lock = ref.watch(appLockProvider);
    return Stack(
      children: [
        // Keep the app alive underneath, but hidden from screen readers
        ExcludeSemantics(excluding: lock.locked, child: child),
        if (lock.locked)
          Positioned.fill(
            child: Navigator(
              onGenerateRoute: (_) => PageRouteBuilder(
                pageBuilder: (_, __, ___) => const LockScreen(),
              ),
            ),
          ),
      ],
    );
  }
}

class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  final _pad = GlobalKey<PinPadState>();
  String? _message;
  DateTime? _lockedUntil;
  Timer? _ticker;
  List<BiometricType> _bio = const [];

  @override
  void initState() {
    super.initState();
    final config = ref.read(appLockProvider).config;
    if (config.lockedUntil != null &&
        config.lockedUntil!.isAfter(DateTime.now())) {
      _startCountdown(config.lockedUntil!);
    }
    if (config.biometrics) {
      ref.read(appLockServiceProvider).availableBiometrics().then((b) {
        if (!mounted) return;
        setState(() => _bio = b);
        if (b.isNotEmpty) _biometric();
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _startCountdown(DateTime until) {
    _lockedUntil = until;
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (DateTime.now().isAfter(until)) {
        _ticker?.cancel();
        setState(() {
          _lockedUntil = null;
          _message = null;
        });
      } else {
        setState(() {});
      }
    });
  }

  Future<void> _biometric() async {
    final ok = await AppLockController.whileSuspended(() => ref
        .read(appLockServiceProvider)
        .authenticateBiometric('Unlock ${AppConstants.appName}'));
    if (ok && mounted) ref.read(appLockProvider.notifier).unlock();
  }

  Future<void> _check(String pin) async {
    final userId = ref.read(currentUserIdProvider);
    if (userId == null) return;
    final result = await ref.read(appLockServiceProvider).checkPin(userId, pin);
    if (!mounted) return;
    if (result.success) {
      ref.read(appLockProvider.notifier).unlock();
      return;
    }
    if (result.lockedUntil != null) {
      _startCountdown(result.lockedUntil!);
      setState(() => _message = 'Too many wrong PINs.');
    } else {
      setState(() => _message = result.attemptsLeft != null &&
              result.attemptsLeft! <= 2
          ? 'Wrong PIN. ${result.attemptsLeft} ${result.attemptsLeft == 1 ? 'try' : 'tries'} left before a short wait.'
          : 'Wrong PIN. Try again.');
    }
  }

  Future<void> _forgot() async {
    final user = ref.read(currentUserProvider);
    final email = user?.email ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Forgot your PIN?'),
        content: Text(
          'To reset it, confirm it is you with your account:\n\n'
          '1. You will be signed out on this phone.\n'
          '2. Sign in again with your password, or use "Forgot password" '
          'to get a 6-digit code at $email.\n'
          '3. Your app PIN is then removed and you can set a new one in '
          'Profile → Privacy & security → App lock.\n\n'
          'Your messages and data are not affected.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Sign out and reset')),
        ],
      ),
    );
    if (ok != true || user == null || !mounted) return;
    await ref.read(appLockServiceProvider).requestPinReset(user.id);
    try {
      await ref.read(authRepositoryProvider).signOut();
    } catch (_) {}
    NotificationService.pendingRoute = null;
    // The lock follows the signed-in user: signing out unlocks.
  }

  @override
  Widget build(BuildContext context) {
    final locked = _lockedUntil != null;
    final wait =
        locked ? _lockedUntil!.difference(DateTime.now()).inSeconds + 1 : 0;
    final name = ref.watch(currentProfileProvider).valueOrNull?.name;

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppColors.creamBackground,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  const Text('🏠', style: TextStyle(fontSize: 48)),
                  const SizedBox(height: 12),
                  Text(
                    name == null ? 'Enter your PIN' : 'Welcome back, $name',
                    style: AppTypography.screenHeading,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    locked
                        ? 'Try again in $wait s'
                        : 'Enter your 6-digit ${AppConstants.appName} PIN',
                    style: AppTypography.small,
                  ),
                  const SizedBox(height: 28),
                  PinPad(
                    key: _pad,
                    enabled: !locked,
                    onCompleted: _check,
                    extraKey: _bio.isEmpty
                        ? null
                        : IconButton(
                            iconSize: 32,
                            tooltip:
                                'Unlock with ${AppLockService.describe(_bio).toLowerCase()}',
                            onPressed: locked ? null : _biometric,
                            icon: Icon(
                              _bio.contains(BiometricType.face)
                                  ? Icons.face_rounded
                                  : Icons.fingerprint_rounded,
                              color: AppColors.primaryCoral,
                            ),
                          ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 40,
                    child: _message == null
                        ? null
                        : Text(_message!,
                            textAlign: TextAlign.center,
                            style: AppTypography.small
                                .copyWith(color: AppColors.error)),
                  ),
                  TextButton(
                    onPressed: _forgot,
                    child: const Text('Forgot PIN?'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
