import 'package:ellimate/shared/models/member_permissions.dart';
import 'package:ellimate/core/services/providers.dart';
import 'package:ellimate/features/apartment/data/apartment_repository.dart';
import 'package:ellimate/features/auth/domain/auth_providers.dart';
import 'package:ellimate/features/settings/presentation/apartment_settings_screen.dart';
import 'package:ellimate/shared/models/apartment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;

class _FakeApartmentRepository extends ApartmentRepository {
  _FakeApartmentRepository({
    required this.onRegenerate,
    required this.onRevoke,
    required this.current,
    this.membersCanShare = false,
  }) : super(
          supa.SupabaseClient(
            'https://example.supabase.co',
            'anon',
            authOptions: const supa.AuthClientOptions(autoRefreshToken: false),
          ),
        );

  final Future<Apartment> Function(String apartmentId) onRegenerate;
  final Future<Apartment> Function(String apartmentId) onRevoke;

  /// What get_invite_info would see (updated by regenerate / revoke).
  Apartment current;
  bool membersCanShare;
  bool fail = false;

  @override
  Future<InviteInfo> fetchInviteInfo(Apartment apartment,
      {required bool isAdmin}) async {
    if (fail) throw Exception('offline');
    final a = current;
    final canShare = a.hasActiveInviteCode && (isAdmin || membersCanShare);
    return InviteInfo(
      code: canShare ? a.inviteCode : null,
      active: a.hasActiveInviteCode,
      updatedAt: a.inviteCodeUpdatedAt,
      revokedAt: a.inviteCodeRevokedAt,
      membersCanShare: membersCanShare,
      canManage: isAdmin,
      canShare: canShare,
    );
  }

  @override
  Future<Apartment> regenerateInviteCode(String apartmentId) async =>
      current = await onRegenerate(apartmentId);

  @override
  Future<Apartment> revokeInviteCode(String apartmentId) async =>
      current = await onRevoke(apartmentId);
}

Widget _wrapSettings({
  required Apartment apartment,
  required bool isAdmin,
  required ApartmentRepository repo,
}) {
  return ProviderScope(
    overrides: [
      apartmentRepositoryProvider.overrideWithValue(repo),
      memberPermissionsProvider
          .overrideWith((ref) => Stream.value(MemberPermissions.defaults)),
      isMainAdminProvider.overrideWithValue(false),
      currentApartmentProvider.overrideWith((ref) async => apartment),
      isAdminProvider.overrideWithValue(isAdmin),
    ],
    child: const MaterialApp(
      home: ApartmentSettingsScreen(),
    ),
  );
}

void main() {
  final baseApt = Apartment(
    id: 'apt-1',
    name: 'Sunrise Flat',
    description: '3B',
    inviteCode: 'ABC123',
    inviteCodeUpdatedAt: DateTime.utc(2026, 12, 3, 10, 0),
    createdBy: 'u1',
    createdAt: DateTime.utc(2026, 12, 1),
    updatedAt: DateTime.utc(2026, 12, 3),
  );

  group('Apartment model invite code parsing', () {
    test('handles active and revoked invite codes', () {
      final active = Apartment.fromJson({
        'id': 'a1',
        'name': 'Flat 1',
        'invite_code': 'XYZ789',
        'invite_code_updated_at': '2026-12-03T10:00:00Z',
        'created_by': 'u1',
        'created_at': '2026-12-01T00:00:00Z',
        'updated_at': '2026-12-03T10:00:00Z',
      });
      expect(active.hasActiveInviteCode, isTrue);
      expect(active.inviteCode, 'XYZ789');

      final revoked = Apartment.fromJson({
        'id': 'a1',
        'name': 'Flat 1',
        'invite_code': null,
        'invite_code_revoked_at': '2026-12-03T11:00:00Z',
        'created_by': 'u1',
        'created_at': '2026-12-01T00:00:00Z',
        'updated_at': '2026-12-03T11:00:00Z',
      });
      expect(revoked.hasActiveInviteCode, isFalse);
      expect(revoked.inviteCode, isNull);
      expect(revoked.inviteCodeRevokedAt, isNotNull);
    });
  });

  group('ApartmentSettingsScreen Invitation Code Management', () {
    testWidgets(
        'admin sees active code, regenerate, and revoke with confirmation',
        (tester) async {
      bool regenerated = false;
      bool revoked = false;
      final repo = _FakeApartmentRepository(
        onRegenerate: (id) async {
          regenerated = true;
          return baseApt.copyWith(inviteCode: 'NEW999');
        },
        onRevoke: (id) async {
          revoked = true;
          return baseApt.copyWith(clearInviteCode: true);
        },
        current: baseApt,
      );

      await tester.pumpWidget(_wrapSettings(
        apartment: baseApt,
        isAdmin: true,
        repo: repo,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Invitation code'), findsOneWidget);
      expect(find.text('ABC123'), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Generate new code'), findsOneWidget);
      expect(find.text('Revoke code'), findsOneWidget);

      // Regenerate with confirmation
      await tester.tap(find.text('Generate new code'));
      await tester.pumpAndSettle();
      expect(find.text('Generate new invitation code?'), findsOneWidget);
      await tester.tap(find.text('Generate New Code'));
      await tester.pumpAndSettle();
      expect(regenerated, isTrue);
      expect(find.text('NEW999'), findsOneWidget);
      expect(find.text('ABC123'), findsNothing);

      // Revoke with confirmation
      await tester.ensureVisible(find.text('Revoke code'));
      await tester.tap(find.text('Revoke code'));
      await tester.pumpAndSettle();
      expect(find.text('Revoke invitation code?'), findsOneWidget);
      await tester.tap(find.text('Revoke Code'));
      await tester.pumpAndSettle();
      expect(revoked, isTrue);
      expect(find.text('Revoked'), findsOneWidget);
      expect(find.text('NEW999'), findsNothing);
    });

    testWidgets('shows revoked state when inviteCode is null', (tester) async {
      final revokedApt = baseApt.copyWith(
        clearInviteCode: true,
        inviteCodeRevokedAt: DateTime.utc(2026, 12, 3, 11, 30),
      );
      final repo = _FakeApartmentRepository(
        onRegenerate: (_) async => baseApt,
        onRevoke: (_) async => revokedApt,
        current: revokedApt,
      );

      await tester.pumpWidget(_wrapSettings(
        apartment: revokedApt,
        isAdmin: true,
        repo: repo,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Revoked'), findsOneWidget);
      expect(find.text('No active invitation code'), findsOneWidget);
      expect(find.text('Generate code'), findsOneWidget);
      expect(find.text('Revoke code'), findsNothing);
    });

    testWidgets(
        'regular member does not see the code unless sharing is allowed',
        (tester) async {
      final repo = _FakeApartmentRepository(
        onRegenerate: (_) async => baseApt,
        onRevoke: (_) async => baseApt,
        current: baseApt,
      );

      await tester.pumpWidget(_wrapSettings(
        apartment: baseApt,
        isAdmin: false,
        repo: repo,
      ));
      await tester.pumpAndSettle();

      expect(find.text('ABC123'), findsNothing);
      expect(find.text('Ask an admin for the invitation'), findsOneWidget);
      expect(find.text('Generate new code'), findsNothing);
      expect(find.text('Revoke code'), findsNothing);
    });

    testWidgets('regular member can share but not manage when allowed',
        (tester) async {
      final repo = _FakeApartmentRepository(
        onRegenerate: (_) async => baseApt,
        onRevoke: (_) async => baseApt,
        current: baseApt,
        membersCanShare: true,
      );

      await tester.pumpWidget(_wrapSettings(
        apartment: baseApt,
        isAdmin: false,
        repo: repo,
      ));
      await tester.pumpAndSettle();

      expect(find.text('ABC123'), findsOneWidget);
      expect(find.byTooltip('Share invitation'), findsOneWidget);
      expect(find.text('Generate new code'), findsNothing);
      expect(find.text('Revoke code'), findsNothing);
    });

    testWidgets(
        'member sees the code as soon as sharing is turned on (no restart)',
        (tester) async {
      final repo = _FakeApartmentRepository(
        onRegenerate: (_) async => baseApt,
        onRevoke: (_) async => baseApt,
        current: baseApt,
      );
      Widget screen(bool open) => ProviderScope(
            overrides: [
              apartmentRepositoryProvider.overrideWithValue(repo),
              memberPermissionsProvider.overrideWith(
                  (ref) => Stream.value(MemberPermissions.defaults)),
      memberPermissionsProvider
          .overrideWith((ref) => Stream.value(MemberPermissions.defaults)),
      isMainAdminProvider.overrideWithValue(false),
              currentApartmentProvider.overrideWith((ref) async => baseApt),
              isAdminProvider.overrideWithValue(false),
            ],
            child: MaterialApp(
              home: open ? const ApartmentSettingsScreen() : const SizedBox(),
            ),
          );

      // Same ProviderScope throughout: leaving and reopening the screen
      // must ask the server again instead of reusing the old answer.
      await tester.pumpWidget(screen(true));
      await tester.pumpAndSettle();
      expect(find.text('Ask an admin for the invitation'), findsOneWidget);

      await tester.pumpWidget(screen(false));
      await tester.pumpAndSettle();
      repo.membersCanShare = true; // an admin allowed sharing meanwhile
      await tester.pumpWidget(screen(true));
      await tester.pumpAndSettle();

      expect(find.text('ABC123'), findsOneWidget);
      expect(find.byTooltip('Copy invitation code'), findsOneWidget);
      expect(find.byTooltip('Share invitation'), findsOneWidget);

      // ...and loses it again when sharing is turned off
      await tester.pumpWidget(screen(false));
      await tester.pumpAndSettle();
      repo.membersCanShare = false;
      await tester.pumpWidget(screen(true));
      await tester.pumpAndSettle();
      expect(find.text('ABC123'), findsNothing);
      expect(find.byTooltip('Share invitation'), findsNothing);
    });

    testWidgets('a failed load shows Retry instead of hiding the invitation',
        (tester) async {
      final repo = _FakeApartmentRepository(
        onRegenerate: (_) async => baseApt,
        onRevoke: (_) async => baseApt,
        current: baseApt,
        membersCanShare: true,
      )..fail = true;

      await tester.pumpWidget(_wrapSettings(
        apartment: baseApt,
        isAdmin: false,
        repo: repo,
      ));
      await tester.pumpAndSettle();
      expect(find.text('Unable to load the invitation'), findsOneWidget);

      repo.fail = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('ABC123'), findsOneWidget);
    });
  });
}
