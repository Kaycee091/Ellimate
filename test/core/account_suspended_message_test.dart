import 'package:ellimate/core/errors/app_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a suspended account gets a clear message, with the support address', () {
    for (final raw in [
      'PostgrestException(message: account_suspended, code: 42501)',
      'AuthException(message: User is banned, statusCode: 400)',
    ]) {
      expect(friendlyError(Exception(raw)), accountSuspendedMessage);
    }
    expect(accountSuspendedMessage, contains('support.ellimate@gmail.com'));
    // Other permission errors keep their wording.
    expect(friendlyError(Exception('permission denied for table x')),
        "You don't have permission to do this.");
  });
}
