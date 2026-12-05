import 'package:flutter/material.dart';
import '../../shared/widgets/back_navigation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../../core/constants/app_constants.dart';
import '../../core/errors/app_exception.dart';
import '../../core/security/app_lock_controller.dart';
import '../../core/security/app_lock_service.dart';
import '../../core/services/providers.dart';
import '../../features/auth/domain/auth_providers.dart';
import 'pin_pad.dart';

/// Full-screen PIN entry; pops with the PIN (or null when cancelled).
class PinEntryPage extends StatefulWidget {
  const PinEntryPage({super.key, required this.title, this.subtitle});
  final String title;
  final String? subtitle;

  static Future<String?> ask(BuildContext context, String title,
          {String? subtitle}) =>
      Navigator.of(context).push<String>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PinEntryPage(title: title, subtitle: subtitle),
      ));

  @override
  State<PinEntryPage> createState() => _PinEntryPageState();
}

class _PinEntryPageState extends State<PinEntryPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Text(widget.title,
                  style: AppTypography.screenHeading,
                  textAlign: TextAlign.center),
              if (widget.subtitle != null) ...[
                const SizedBox(height: 6),
                Text(widget.subtitle!,
                    style: AppTypography.small, textAlign: TextAlign.center),
              ],
              const SizedBox(height: 28),
              PinPad(
                onCompleted: (pin) async => Navigator.pop(context, pin),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AppLockSettingsScreen extends ConsumerStatefulWidget {
  const AppLockSettingsScreen({super.key});

  @override
  ConsumerState<AppLockSettingsScreen> createState() =>
      _AppLockSettingsScreenState();
}

class _AppLockSettingsScreenState extends ConsumerState<AppLockSettingsScreen> {
  bool _busy = false;

  static const _timeouts = <(Duration, String)>[
    (Duration.zero, 'Immediately'),
    (Duration(minutes: 1), 'After 1 minute'),
    (Duration(minutes: 5), 'After 5 minutes'),
    (Duration(minutes: 15), 'After 15 minutes'),
  ];

  AppLockService get _service => ref.read(appLockServiceProvider);
  String? get _userId => ref.read(currentUserIdProvider);

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      await ref.read(appLockProvider.notifier).reload();
    } on AppException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Asks for a new PIN twice. Returns it, or null if cancelled.
  Future<String?> _newPin() async {
    for (var attempt = 0; attempt < 5; attempt++) {
      if (!mounted) return null;
      final first = await PinEntryPage.ask(context, 'Create a 6-digit PIN',
          subtitle: 'Avoid easy PINs like 123456 or your birthday.');
      if (first == null) return null;
      if (RegExp(r'^(\d)\1{5}$').hasMatch(first) ||
          '0123456789'.contains(first) ||
          '9876543210'.contains(first)) {
        _snack('That PIN is too easy to guess. Choose another.');
        continue;
      }
      if (!mounted) return null;
      final second = await PinEntryPage.ask(context, 'Confirm your PIN');
      if (second == null) return null;
      if (second == first) return first;
      _snack('The PINs did not match. Try again.');
    }
    return null;
  }

  /// Asks for the current PIN (with lockouts). True when correct.
  Future<bool> _verifyCurrent(String title) async {
    final id = _userId;
    if (id == null) return false;
    final pin = await PinEntryPage.ask(context, title);
    if (pin == null) return false;
    final r = await _service.checkPin(id, pin);
    if (r.success) return true;
    _snack(r.lockedUntil != null
        ? 'Too many wrong PINs. Wait a moment and try again.'
        : 'Wrong PIN.');
    return false;
  }

  Future<void> _turnOn() => _run(() async {
        final id = _userId;
        if (id == null) return;
        final pin = await _newPin();
        if (pin == null) return;
        await _service.setPin(id, pin);
        _snack('App lock is on.');
      });

  Future<void> _changePin() => _run(() async {
        final id = _userId;
        if (id == null) return;
        if (!await _verifyCurrent('Enter your current PIN')) return;
        final pin = await _newPin();
        if (pin == null) return;
        await _service.setPin(id, pin);
        _snack('PIN changed.');
      });

  Future<void> _turnOff() => _run(() async {
        final id = _userId;
        if (id == null) return;
        if (!await _verifyCurrent('Enter your PIN to turn off app lock')) {
          return;
        }
        await _service.clear(id);
        _snack('App lock is off.');
      });

  Future<void> _setTimeout(Duration d) => _run(() async {
        final id = _userId;
        if (id != null) await _service.setTimeout(id, d);
      });

  /// Confirms the account password with the server (never stored).
  Future<bool> _confirmPassword() async {
    final email = ref.read(currentUserProvider)?.email;
    if (email == null) return false;
    final controller = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm it is you'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Enter the password of $email.'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              autofillHints: const [AutofillHints.password],
              decoration: const InputDecoration(labelText: 'Password'),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('Continue')),
        ],
      ),
    );
    controller.dispose();
    if (password == null || password.isEmpty) return false;
    try {
      await ref
          .read(authRepositoryProvider)
          .signIn(email: email, password: password);
      return true;
    } on AppException catch (e) {
      _snack(e.message);
      return false;
    }
  }

  Future<void> _setBiometrics(bool on) => _run(() async {
        final id = _userId;
        if (id == null) return;
        if (!on) {
          await _service.setBiometrics(id, false);
          return;
        }
        final types = await _service.availableBiometrics();
        if (types.isEmpty) {
          _snack('No fingerprint or face is set up on this phone. Add one in '
              "the phone's security settings first.");
          return;
        }
        if (!await _confirmPassword() || !mounted) return;
        final kind = AppLockService.describe(types).toLowerCase();
        final agree = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Unlock with $kind?'),
            content: Text(
              'Your phone checks your $kind; ${AppConstants.appName} never '
              'sees or stores it. Anyone whose $kind is registered on this '
              'phone will be able to unlock the app. Your PIN keeps working.',
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Not now')),
              TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Allow')),
            ],
          ),
        );
        if (agree != true) return;
        final ok = await AppLockController.whileSuspended(() =>
            _service.authenticateBiometric('Confirm to turn on $kind unlock'));
        if (!ok) {
          _snack('Could not confirm your $kind. Try again.');
          return;
        }
        await _service.setBiometrics(id, true);
        _snack('${AppLockService.describe(types)} unlock is on.');
      });

  @override
  Widget build(BuildContext context) {
    final lock = ref.watch(appLockProvider);
    final config = lock.config;

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('App lock', style: AppTypography.sectionHeading),
      ),
      body: !AppLockService.supported
          ? Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'App lock is available in the ${AppConstants.appName} '
                'apps for Android and iOS.',
                style: AppTypography.body,
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  'Ask for a 6-digit PIN (or your fingerprint or face) when '
                  'opening ${AppConstants.appName}. This is separate '
                  'from your account password and only applies to this phone.',
                  style: AppTypography.body
                      .copyWith(color: AppColors.secondaryText),
                ),
                const SizedBox(height: 20),
                _Card(children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.pin_outlined,
                        color: AppColors.primaryNavy),
                    title: const Text('App lock'),
                    subtitle: Text(config.enabled ? 'On' : 'Off'),
                    value: config.enabled,
                    onChanged: _busy || !lock.loaded
                        ? null
                        : (v) => v ? _turnOn() : _turnOff(),
                  ),
                  if (config.enabled) ...[
                    const Divider(height: 1, color: AppColors.lightBorder),
                    ListTile(
                      leading: const Icon(Icons.password_rounded,
                          color: AppColors.primaryNavy),
                      title: const Text('Change PIN'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _busy ? null : _changePin,
                    ),
                    const Divider(height: 1, color: AppColors.lightBorder),
                    SwitchListTile(
                      secondary: const Icon(Icons.fingerprint_rounded,
                          color: AppColors.primaryNavy),
                      title: const Text('Fingerprint or face unlock'),
                      subtitle: const Text(
                          'Needs your account password once to turn on'),
                      value: config.biometrics,
                      onChanged: _busy ? null : _setBiometrics,
                    ),
                  ],
                ]),
                if (config.enabled) ...[
                  const SizedBox(height: 20),
                  Text('Lock the app', style: AppTypography.sectionHeading),
                  const SizedBox(height: 8),
                  _Card(children: [
                    RadioGroup<Duration>(
                      groupValue: config.timeout,
                      onChanged: (d) {
                        if (d != null && !_busy) _setTimeout(d);
                      },
                      child: Column(
                        children: [
                          for (final t in _timeouts)
                            RadioListTile<Duration>(
                              value: t.$1,
                              title: Text(t.$2),
                            ),
                        ],
                      ),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  Text(
                    'Forgot your PIN? Tap "Forgot PIN?" on the lock screen. '
                    'You will confirm your account by email code or password, '
                    'then set a new PIN. After too many wrong PINs the app asks '
                    'you to wait a few minutes; it never locks your account.',
                    style: AppTypography.small,
                  ),
                ],
              ],
            ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: AppColors.cardSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.lightBorder),
        ),
        child: Column(children: children),
      );
}
