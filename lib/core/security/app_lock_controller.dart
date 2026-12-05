import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/auth/domain/auth_providers.dart';
import '../services/providers.dart';
import 'app_lock_service.dart';

final appLockServiceProvider =
    Provider<AppLockService>((_) => AppLockService());

class AppLockState {
  const AppLockState({
    this.userId,
    this.config = AppLockConfig.disabled,
    this.locked = false,
    this.loaded = false,
  });

  final String? userId;
  final AppLockConfig config;
  final bool locked;
  final bool loaded;

  AppLockState copyWith({AppLockConfig? config, bool? locked, bool? loaded}) =>
      AppLockState(
        userId: userId,
        config: config ?? this.config,
        locked: locked ?? this.locked,
        loaded: loaded ?? this.loaded,
      );
}

/// Decides when the app is locked: at start-up and after the app spent
/// longer than the chosen time in the background.
final appLockProvider =
    StateNotifierProvider<AppLockController, AppLockState>((ref) {
  final userId = ref.watch(currentUserIdProvider);
  return AppLockController(ref, userId);
});

class AppLockController extends StateNotifier<AppLockState>
    with WidgetsBindingObserver {
  AppLockController(this._ref, String? userId)
      : super(AppLockState(userId: userId)) {
    WidgetsBinding.instance.addObserver(this);
    _authSub = _ref
        .read(supabaseClientProvider)
        .auth
        .onAuthStateChange
        .listen(_onAuth);
    // Lock a session restored at app start, not one the user just signed
    // in to with their password.
    _init(lockNow: _coldStart);
    _coldStart = false;
  }

  static bool _coldStart = true;

  final Ref _ref;
  StreamSubscription<AuthState>? _authSub;
  DateTime? _backgroundSince;

  /// Set while a system sheet we opened (biometric prompt, file picker…)
  /// sends the app to the background, so returning does not lock again.
  static int _suspended = 0;

  AppLockService get _service => _ref.read(appLockServiceProvider);
  String? get _userId => state.userId;

  Future<void> _init({required bool lockNow}) async {
    final id = _userId;
    if (id == null || !AppLockService.supported) {
      state = state.copyWith(loaded: true, locked: false);
      return;
    }
    // A reset requested from the lock screen completes once the account
    // has been verified again (sign-in or email recovery code).
    await _service.takePinReset(id);
    final config = await _service.load(id);
    if (!mounted) return;
    state = state.copyWith(
      config: config,
      loaded: true,
      locked: lockNow && config.enabled,
    );
  }

  void _onAuth(AuthState data) {
    final id = _userId;
    if (id == null) return;
    if (data.event == AuthChangeEvent.signedIn ||
        data.event == AuthChangeEvent.passwordRecovery) {
      _service.takePinReset(id).then((reset) {
        if (reset) reload();
      });
    }
  }

  Future<void> reload() => _init(lockNow: false);

  /// Run [action] (which may open a system screen) without locking when the
  /// user comes back.
  static Future<T> whileSuspended<T>(Future<T> Function() action) async {
    _suspended++;
    try {
      return await action();
    } finally {
      // The resume event arrives a little after the action completes
      Future.delayed(const Duration(seconds: 1), () => _suspended--);
    }
  }

  @override
  // `state` is the notifier's state here
  // ignore: avoid_renaming_method_parameters
  void didChangeAppLifecycleState(AppLifecycleState life) {
    if (!state.config.enabled || state.locked) return;
    switch (life) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        if (_suspended == 0) _backgroundSince ??= DateTime.now();
      case AppLifecycleState.resumed:
        final since = _backgroundSince;
        _backgroundSince = null;
        if (since != null &&
            _suspended == 0 &&
            DateTime.now().difference(since) >= state.config.timeout) {
          state = state.copyWith(locked: true);
        }
      default:
        break;
    }
  }

  void unlock() {
    _backgroundSince = null;
    state = state.copyWith(locked: false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _authSub?.cancel();
    super.dispose();
  }
}
