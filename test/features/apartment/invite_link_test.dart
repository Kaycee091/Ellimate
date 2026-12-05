import 'package:ellimate/core/services/pending_invite.dart';
import 'package:ellimate/features/apartment/presentation/invite_share.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('invitation link and message', () {
    test('no verified domain: no link, short text with the code', () {
      expect(inviteLink('ABCD2345', host: ''), isNull);
      final text = inviteMessage('Sunrise Flat', 'ABCD2345', host: '');
      expect(text, contains('ABCD2345'));
      expect(text, contains('Sunrise Flat'));
      expect(text, contains('Join apartment'));
      // Custom-scheme links are not clickable in most apps: never shared
      expect(text, isNot(contains('ellimate://')));
      expect(text, isNot(contains('http')));
      expect(text.split('\n').length, lessThanOrEqualTo(3));
    });

    test('with a domain: a clickable https link to /join', () {
      final link = inviteLink('ABCD2345', host: 'ellimate.example');
      expect(link, 'https://ellimate.example/join?code=ABCD2345');
      final text =
          inviteMessage('Sunrise Flat', 'ABCD2345', host: 'ellimate.example');
      expect(text, contains('https://ellimate.example/join?code=ABCD2345'));
      expect(text, contains('ABCD2345'));
    });

    test('the code is encoded, never injected into the link', () {
      final link = inviteLink('AB&x=1#', host: 'ellimate.example')!;
      final uri = Uri.parse(link);
      expect(uri.host, 'ellimate.example');
      expect(uri.path, '/join');
      expect(uri.queryParameters, {'code': 'AB&x=1#'});
    });

    test('the build has no domain configured by default', () {
      expect(inviteLink('ABCD2345'), isNull);
    });
  });

  group('reading a code from what the user received', () {
    test('https link, custom link, message or bare code', () {
      expect(
          PendingInvite.normalize(
              'https://ellimate.example/join?code=abcd2345'),
          'ABCD2345');
      expect(PendingInvite.normalize('ellimate://join?code=ABCD2345'),
          'ABCD2345');
      expect(
          PendingInvite.normalize(
              'Join "Flat" on ElliMate.\nInvitation code: abcd2345\nOpen…'),
          'ABCD2345');
      expect(PendingInvite.normalize('  abcd-2345 '), 'ABCD2345');
    });

    test('junk gives an empty or harmless code (the server rejects it)', () {
      expect(PendingInvite.normalize(''), '');
      expect(PendingInvite.normalize('<script>'), 'SCRIPT');
      expect(PendingInvite.normalize("'; drop table x; --"),
          matches(RegExp(r'^[A-Z0-9]*$')));
    });
  });
}
