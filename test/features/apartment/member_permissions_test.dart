import 'dart:io';

import 'package:ellimate/shared/models/apartment.dart';
import 'package:ellimate/shared/models/member_permissions.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MemberPermissions', () {
    test('defaults keep today\'s behaviour (admin-only, meetings open)', () {
      final d = MemberPermissions.defaults;
      for (final p in MemberPermission.values) {
        expect(d.allows(p), p == MemberPermission.startCalls, reason: p.name);
      }
    });

    test('parses the database row; missing columns use defaults', () {
      final p = MemberPermissions.fromJson({
        'apartment_id': 'a',
        'create_polls': true,
        'start_calls': false,
      });
      expect(p.allows(MemberPermission.createPolls), isTrue);
      expect(p.allows(MemberPermission.startCalls), isFalse);
      expect(p.allows(MemberPermission.manageRoles), isFalse);
      expect(p.allows(MemberPermission.postUpdates), isFalse);
    });

    test('admins may always; members only when allowed', () {
      final off = MemberPermissions.defaults;
      final on = off.copyWith(MemberPermission.createExpenses, true);
      expect(off.may(MemberPermission.createExpenses, isAdmin: true), isTrue);
      expect(off.may(MemberPermission.createExpenses, isAdmin: false), isFalse);
      expect(on.may(MemberPermission.createExpenses, isAdmin: false), isTrue);
    });

    test('members change only their own items, and only while allowed', () {
      final on = MemberPermissions.defaults.copyWith(MemberPermission.manageChores, true);
      bool can(MemberPermissions p, {bool admin = false, String? by}) => p.mayChange(
          MemberPermission.manageChores,
          isAdmin: admin,
          me: 'bob',
          createdBy: by);
      expect(can(on, by: 'bob'), isTrue);
      expect(can(on, by: 'cara'), isFalse);
      expect(can(on, by: null), isFalse);
      expect(can(MemberPermissions.defaults, by: 'bob'), isFalse); // switched off
      expect(can(MemberPermissions.defaults, admin: true, by: 'cara'), isTrue);
    });

    test('every permission maps to a column of migration 012', () {
      final sql = File('supabase/migrations/012_member_permissions.sql').readAsStringSync();
      final cols = MemberPermission.values.map((p) => p.column).toSet();
      expect(cols, hasLength(6));
      for (final c in cols) {
        expect(sql, contains('$c BOOLEAN NOT NULL DEFAULT'), reason: c);
        expect(sql, contains("WHEN '$c'"), reason: c);
      }
    });
  });

  test('activity history describes permission changes', () {
    final a = ApartmentActivity.fromJson({
      'id': '1',
      'apartment_id': 'a',
      'actor_id': 'ada',
      'action': 'member_permissions_changed',
      'target_user_id': null,
      'details': {'create_polls': true, 'start_calls': false},
      'created_at': '2026-12-05T10:00:00Z',
    });
    final text = a.describe((id) => id == 'ada' ? 'Ada' : '?');
    expect(text, contains('Ada allowed members: create polls'));
    expect(text, contains('stopped members: start voice and video calls'));
  });

  group('server-side enforcement (source checks)', () {
    final sql = File('supabase/migrations/012_member_permissions.sql').readAsStringSync();

    test('runs as one transaction and keeps RLS on', () {
      expect(sql, contains('BEGIN;'));
      expect(sql.trimRight(), endsWith('COMMIT;'));
      expect(sql, contains('ALTER TABLE public.apartment_member_permissions ENABLE ROW LEVEL SECURITY'));
      expect(sql, isNot(contains('DISABLE ROW LEVEL SECURITY')));
      expect(sql, contains('REVOKE ALL ON public.apartment_member_permissions FROM anon, authenticated'));
    });

    test('every creating function is patched, and fails loudly if it cannot be', () {
      for (final fn in [
        'save_poll', 'set_poll_status', 'delete_poll', 'get_poll_results',
        'save_expense', 'delete_expense', 'save_chore',
        'create_meeting', 'start_meeting', 'set_member_role',
      ]) {
        expect(sql, contains("ellimate_patch('public.$fn'"), reason: fn);
      }
      expect(sql, contains('expected 1); nothing was changed'));
    });

    test('only the main admin hands out role management', () {
      expect(sql, contains("p_changes ? 'manage_roles'"));
      expect(sql, contains("RAISE EXCEPTION 'only_owner'"));
    });
  });

  group('app gating uses the permissions (no admin-only checks left)', () {
    String read(String p) => File(p).readAsStringSync();

    test('create buttons follow the member permissions', () {
      expect(read('lib/features/polls/presentation/polls_screen.dart'),
          contains('canDoProvider(MemberPermission.createPolls)'));
      expect(read('lib/features/updates/presentation/updates_screen.dart'),
          contains('canDoProvider(MemberPermission.postUpdates)'));
      expect(read('lib/features/chores/presentation/chores_screen.dart'),
          contains('canDoProvider(MemberPermission.manageChores)'));
      expect(read('lib/features/expenses/presentation/expenses_screen.dart'),
          contains('canDoProvider(MemberPermission.createExpenses)'));
      expect(read('lib/features/meetings/presentation/meetings_screen.dart'),
          contains('canDoProvider(MemberPermission.startCalls)'));
    });

    test('transferring the main-admin role stays with the main admin', () {
      final r = read('lib/features/roommates/presentation/roommates_screen.dart');
      expect(r, contains("if (iAmOwner && canChangeRole)\n                      const PopupMenuItem(\n                        value: 'transfer'"));
    });

    test('Member permissions is in Apartment settings, once', () {
      final s = read('lib/features/settings/presentation/apartment_settings_screen.dart');
      expect(RegExp('MemberPermissionsSection\\(').allMatches(s), hasLength(1));
    });
  });
}
