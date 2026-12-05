import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// What the app lock knows about one account on this device.
class AppLockConfig {
  const AppLockConfig({
    required this.pinSet,
    required this.biometrics,
    required this.timeout,
    required this.failedAttempts,
    this.lockedUntil,
  });

  static const disabled = AppLockConfig(
    pinSet: false,
    biometrics: false,
    timeout: Duration.zero,
    failedAttempts: 0,
  );

  final bool pinSet;
  final bool biometrics;

  /// How long the app may stay in the background before asking again.
  final Duration timeout;
  final int failedAttempts;
  final DateTime? lockedUntil;

  bool get enabled => pinSet;
}

/// Local app lock: an optional 6-digit PIN and device biometrics.
///
/// * The PIN never leaves the device and is never stored: only a salted
///   PBKDF2-HMAC-SHA256 hash, in the platform's secure storage (Android
///   Keystore-backed encrypted preferences, iOS Keychain).
/// * Fingerprints and faces are checked by the operating system
///   ([LocalAuthentication]); the app only learns "matched" or not.
/// * Settings are per account, so a different account on the same phone
///   starts without a lock.
class AppLockService {
  AppLockService({FlutterSecureStorage? storage, LocalAuthentication? auth})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            ),
        _auth = auth ?? LocalAuthentication();

  final FlutterSecureStorage _storage;
  final LocalAuthentication _auth;

  static const pinLength = 6;
  static const _iterations = 120000;

  /// App lock needs the phone's secure storage and biometrics.
  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  String _k(String userId, String name) => 'applock.$userId.$name';

  static bool isValidPin(String pin) => RegExp(r'^\d{6}$').hasMatch(pin);

  /// Seconds to wait after [failed] wrong PINs in a row. Never permanent.
  static int lockoutSeconds(int failed) {
    if (failed < 5) return 0;
    if (failed < 8) return 30;
    if (failed < 10) return 120;
    return 300;
  }

  Future<AppLockConfig> load(String userId) async {
    if (!supported) return AppLockConfig.disabled;
    try {
      final all = await _storage.readAll();
      final hash = all[_k(userId, 'pin')];
      final until = int.tryParse(all[_k(userId, 'lockedUntil')] ?? '');
      return AppLockConfig(
        pinSet: hash != null && hash.isNotEmpty,
        biometrics: all[_k(userId, 'bio')] == '1',
        timeout: Duration(
            seconds: int.tryParse(all[_k(userId, 'timeout')] ?? '') ?? 0),
        failedAttempts: int.tryParse(all[_k(userId, 'failed')] ?? '') ?? 0,
        lockedUntil:
            until == null ? null : DateTime.fromMillisecondsSinceEpoch(until),
      );
    } catch (_) {
      return AppLockConfig.disabled;
    }
  }

  // --------------------------------------------------------------- PIN hash

  static Uint8List _pbkdf2(List<int> password, List<int> salt, int iterations) {
    final hmac = Hmac(sha256, password);
    // One 32-byte block is all we need (block index 1)
    final block = Uint8List.fromList([...salt, 0, 0, 0, 1]);
    var u = Uint8List.fromList(hmac.convert(block).bytes);
    final out = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = Uint8List.fromList(hmac.convert(u).bytes);
      for (var j = 0; j < out.length; j++) {
        out[j] ^= u[j];
      }
    }
    return out;
  }

  static String _hashJob(List<Object> args) {
    final pin = args[0] as String;
    final salt = base64Decode(args[1] as String);
    final iterations = args[2] as int;
    return base64Encode(_pbkdf2(utf8.encode(pin), salt, iterations));
  }

  /// "v1$iterations$salt$hash" (PBKDF2-HMAC-SHA256, 16-byte random salt).
  @visibleForTesting
  static Future<String> hashPin(String pin,
      {List<int>? salt, int iterations = _iterations}) async {
    final s =
        salt ?? List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final saltB64 = base64Encode(s);
    final hash = await compute(_hashJob, [pin, saltB64, iterations]);
    return 'v1\$$iterations\$$saltB64\$$hash';
  }

  @visibleForTesting
  static Future<bool> verifyHash(String pin, String stored) async {
    final parts = stored.split(r'$');
    if (parts.length != 4 || parts[0] != 'v1') return false;
    final iterations = int.tryParse(parts[1]);
    if (iterations == null) return false;
    final computed = await compute(_hashJob, [pin, parts[2], iterations]);
    // Constant-time comparison
    final a = utf8.encode(computed);
    final b = utf8.encode(parts[3]);
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  Future<void> setPin(String userId, String pin) async {
    if (!isValidPin(pin)) {
      throw ArgumentError('The PIN must be exactly 6 digits.');
    }
    await _storage.write(key: _k(userId, 'pin'), value: await hashPin(pin));
    await _resetFailures(userId);
  }

  /// Checks a PIN, counting failures and applying temporary lockouts.
  Future<PinCheck> checkPin(String userId, String pin) async {
    final config = await load(userId);
    final now = DateTime.now();
    if (config.lockedUntil != null && config.lockedUntil!.isAfter(now)) {
      return PinCheck.lockedOut(config.lockedUntil!);
    }
    final stored = await _storage.read(key: _k(userId, 'pin'));
    if (stored == null) return const PinCheck.ok();
    if (await verifyHash(pin, stored)) {
      await _resetFailures(userId);
      return const PinCheck.ok();
    }
    final failed = config.failedAttempts + 1;
    await _storage.write(key: _k(userId, 'failed'), value: '$failed');
    final wait = lockoutSeconds(failed);
    if (wait > 0) {
      final until = now.add(Duration(seconds: wait));
      await _storage.write(
          key: _k(userId, 'lockedUntil'),
          value: '${until.millisecondsSinceEpoch}');
      return PinCheck.lockedOut(until);
    }
    return PinCheck.wrong(5 - failed);
  }

  Future<void> _resetFailures(String userId) async {
    await _storage.delete(key: _k(userId, 'failed'));
    await _storage.delete(key: _k(userId, 'lockedUntil'));
  }

  Future<void> setTimeout(String userId, Duration timeout) =>
      _storage.write(key: _k(userId, 'timeout'), value: '${timeout.inSeconds}');

  Future<void> setBiometrics(String userId, bool on) => on
      ? _storage.write(key: _k(userId, 'bio'), value: '1')
      : _storage.delete(key: _k(userId, 'bio'));

  /// Turns the lock off and forgets the PIN hash and biometric choice.
  Future<void> clear(String userId) async {
    for (final n in ['pin', 'bio', 'timeout', 'failed', 'lockedUntil']) {
      await _storage.delete(key: _k(userId, n));
    }
  }

  // ------------------------------------------------- forgotten PIN recovery

  /// Remembers that this account asked to reset its PIN; the PIN is
  /// cleared once the account is verified again through Supabase.
  Future<void> requestPinReset(String userId) =>
      _storage.write(key: _k(userId, 'resetPending'), value: '1');

  Future<bool> takePinReset(String userId) async {
    final pending = await _storage.read(key: _k(userId, 'resetPending')) == '1';
    if (pending) {
      await _storage.delete(key: _k(userId, 'resetPending'));
      await clear(userId);
    }
    return pending;
  }

  // ------------------------------------------------------------- biometrics

  /// Fingerprint / face available and enrolled on this device.
  Future<List<BiometricType>> availableBiometrics() async {
    if (!supported) return const [];
    try {
      if (!await _auth.isDeviceSupported()) return const [];
      if (!await _auth.canCheckBiometrics) return const [];
      return await _auth.getAvailableBiometrics();
    } catch (_) {
      return const [];
    }
  }

  /// Asks the OS to check the user's fingerprint or face. Never throws:
  /// any failure means "use the PIN".
  Future<bool> authenticateBiometric(String reason) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
    } catch (_) {
      return false;
    }
  }

  static String describe(List<BiometricType> types) {
    if (types.contains(BiometricType.face)) return 'Face';
    if (types.contains(BiometricType.fingerprint)) return 'Fingerprint';
    if (types.isNotEmpty) return 'Biometrics';
    return 'Biometrics';
  }
}

class PinCheck {
  const PinCheck.ok()
      : success = true,
        attemptsLeft = null,
        lockedUntil = null;
  const PinCheck.wrong(this.attemptsLeft)
      : success = false,
        lockedUntil = null;
  const PinCheck.lockedOut(DateTime this.lockedUntil)
      : success = false,
        attemptsLeft = 0;

  final bool success;
  final int? attemptsLeft;
  final DateTime? lockedUntil;
}
