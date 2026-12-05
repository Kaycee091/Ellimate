import 'dart:convert';

import 'package:ellimate/core/security/app_lock_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PIN hash', () {
    test('matches the published PBKDF2-HMAC-SHA256 test vectors', () async {
      // Vectors for P="password", S="salt", dkLen=32.
      const vectors = {
        1: '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
        2: 'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43',
        4096:
            'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
      };
      for (final e in vectors.entries) {
        final stored = await AppLockService.hashPin('password',
            salt: utf8.encode('salt'), iterations: e.key);
        final parts = stored.split(r'$');
        expect(parts[0], 'v1');
        expect(parts[1], '${e.key}');
        expect(_hex(base64Decode(parts[3])), e.value, reason: 'c=${e.key}');
      }
    });

    test('stores no plaintext and uses a random salt', () async {
      final a = await AppLockService.hashPin('123456', iterations: 1000);
      final b = await AppLockService.hashPin('123456', iterations: 1000);
      expect(a, isNot(contains('123456')));
      expect(a, isNot(b)); // different salts
      expect(await AppLockService.verifyHash('123456', a), isTrue);
      expect(await AppLockService.verifyHash('123456', b), isTrue);
      expect(await AppLockService.verifyHash('123457', a), isFalse);
    });

    test('rejects malformed stored values', () async {
      expect(await AppLockService.verifyHash('123456', ''), isFalse);
      expect(await AppLockService.verifyHash('123456', '123456'), isFalse);
      expect(await AppLockService.verifyHash('123456', r'v2$1$AA==$AA=='),
          isFalse);
      expect(await AppLockService.verifyHash('123456', r'v1$x$AA==$AA=='),
          isFalse);
    });

    test('only 6-digit PINs are valid', () {
      expect(AppLockService.isValidPin('012345'), isTrue);
      expect(AppLockService.isValidPin('12345'), isFalse);
      expect(AppLockService.isValidPin('1234567'), isFalse);
      expect(AppLockService.isValidPin('12a456'), isFalse);
      expect(AppLockService.isValidPin(' 23456'), isFalse);
    });
  });

  test('lockout grows with failures and is never permanent', () {
    expect(AppLockService.lockoutSeconds(0), 0);
    expect(AppLockService.lockoutSeconds(4), 0);
    expect(AppLockService.lockoutSeconds(5), 30);
    expect(AppLockService.lockoutSeconds(7), 30);
    expect(AppLockService.lockoutSeconds(8), 120);
    expect(AppLockService.lockoutSeconds(10), 300);
    expect(AppLockService.lockoutSeconds(1000), 300);
  });

  group('service with secure storage', () {
    late AppLockService service;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      service = AppLockService();
    });

    test('off by default, on after setting a PIN, per account', () async {
      expect((await service.load('u1')).enabled, isFalse);
      await service.setPin('u1', '246810');
      expect((await service.load('u1')).enabled, isTrue);
      expect((await service.load('u2')).enabled, isFalse);
      // Only a hash is stored.
      final all = await const FlutterSecureStorage().readAll();
      expect(all.values.any((v) => v.contains('246810')), isFalse);
    });

    test('rejects invalid PINs', () async {
      expect(() => service.setPin('u1', '1234'), throwsArgumentError);
    });

    test('correct PIN unlocks and resets failures', () async {
      await service.setPin('u1', '246810');
      final wrong = await service.checkPin('u1', '000000');
      expect(wrong.success, isFalse);
      expect(wrong.attemptsLeft, 4);
      expect((await service.checkPin('u1', '246810')).success, isTrue);
      expect((await service.load('u1')).failedAttempts, 0);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('five wrong PINs lock out temporarily, even for the right PIN',
        () async {
      await service.setPin('u1', '246810');
      PinCheck last = const PinCheck.ok();
      for (var i = 0; i < 5; i++) {
        last = await service.checkPin('u1', '111111');
      }
      expect(last.success, isFalse);
      expect(last.lockedUntil, isNotNull);
      expect(last.lockedUntil!.difference(DateTime.now()).inSeconds,
          inInclusiveRange(25, 30));
      final during = await service.checkPin('u1', '246810');
      expect(during.success, isFalse);
      expect(during.lockedUntil, isNotNull);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('settings and clearing', () async {
      await service.setPin('u1', '246810');
      await service.setBiometrics('u1', true);
      await service.setTimeout('u1', const Duration(minutes: 5));
      var c = await service.load('u1');
      expect(c.biometrics, isTrue);
      expect(c.timeout, const Duration(minutes: 5));
      await service.clear('u1');
      c = await service.load('u1');
      expect(c.enabled, isFalse);
      expect(c.biometrics, isFalse);
    });

    test('forgotten PIN is cleared only after a pending reset is taken',
        () async {
      await service.setPin('u1', '246810');
      expect(await service.takePinReset('u1'), isFalse);
      expect((await service.load('u1')).enabled, isTrue);
      await service.requestPinReset('u1');
      expect((await service.load('u1')).enabled, isTrue);
      expect(await service.takePinReset('u1'), isTrue);
      expect((await service.load('u1')).enabled, isFalse);
      expect(await service.takePinReset('u1'), isFalse);
    });
  });
}
