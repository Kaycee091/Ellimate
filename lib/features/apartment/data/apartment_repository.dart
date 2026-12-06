import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/utils/invite_code_generator.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/models/roommate_profile.dart';
import '../../../shared/models/member_permissions.dart';

/// The database has no preview function yet (before migration 009); the
/// join itself still validates the code.
class InvitePreviewUnavailable implements Exception {}

/// [AppException.code] when the user already belongs to the apartment the
/// invitation is for.
const alreadyMemberCode = 'already_member';

class ApartmentRepository {
  ApartmentRepository(this._supabase);

  final SupabaseClient _supabase;

  /// Maps the error codes raised by the SQL RPCs to friendly exceptions.
  Never _throwFromDb(Object e, String fallback) {
    final msg =
        (e is PostgrestException ? e.message : e.toString()).toLowerCase();
    if (msg.contains('invalid_invite_code')) {
      throw const NotFoundException(
        message:
            'This invitation is not valid. It may have been revoked or replaced by a new code.',
      );
    }
    if (msg.contains('already_member')) {
      // The join screen treats this as success: a retry after a join whose
      // response was lost lands here.
      throw const ConflictException(
        message: 'You are already a member of this apartment.',
        code: alreadyMemberCode,
      );
    }
    if (msg.contains('already_in_apartment')) {
      throw const ConflictException(
        message:
            'You already belong to an apartment. Leave it first (Profile → Apartment settings) to create or join another.',
      );
    }
    if (msg.contains('invalid_apartment_name')) {
      throw const ValidationException(
          message: 'Please enter an apartment name.');
    }
    if (msg.contains('invite_code_conflict')) {
      throw const ConflictException(
        message: 'Could not generate a unique invite code. Please try again.',
      );
    }
    if (msg.contains('cannot_remove_owner')) {
      throw const AppAuthException(
        message: 'The main admin cannot be removed from the apartment.',
      );
    }
    if (msg.contains('only_owner_removes_admins')) {
      throw const AppAuthException(
        message: 'Only the main admin can remove another admin.',
      );
    }
    if (msg.contains('cannot_change_owner_role')) {
      throw const ValidationException(
        message: 'Transfer the main admin role first.',
      );
    }
    if (msg.contains('only_owner')) {
      throw const AppAuthException(
        message: 'Only the main admin can do this.',
      );
    }
    if (msg.contains('invalid_new_owner')) {
      throw const ValidationException(
        message: 'Choose another roommate to become main admin.',
      );
    }
    if (msg.contains('cannot_remove_self')) {
      throw const ValidationException(
        message: 'Use "Leave apartment" to remove yourself.',
      );
    }
    if (msg.contains('not_member')) {
      throw const NotFoundException(
        message: 'That person is no longer a member of this apartment.',
      );
    }
    if (msg.contains('not_authenticated') || msg.contains('unauthorized')) {
      throw const AppAuthException(
        message: "You don't have permission to do this.",
      );
    }
    if (msg.contains('socket') ||
        msg.contains('failed host lookup') ||
        msg.contains('connection')) {
      throw const NetworkException();
    }
    throw DatabaseException(message: fallback, originalError: e);
  }

  Future<Apartment> createApartment({
    required String name,
    String? description,
    required String userId,
  }) async {
    try {
      // The server checks the code is unique (other apartments are hidden
      // from us by RLS) and generates a fresh one if needed.
      final data = await _supabase.rpc('create_apartment_with_admin', params: {
        'p_name': name.trim(),
        'p_description': description?.trim(),
        'p_invite_code': InviteCodeGenerator.generate(),
        'p_user_id': userId,
      });

      if (data == null) {
        throw const DatabaseException(
          message: 'Unable to create apartment. Please try again.',
        );
      }

      return Apartment.fromJson(Map<String, dynamic>.from(data as Map));
    } on AppException {
      rethrow;
    } catch (e) {
      _throwFromDb(e, 'Unable to create apartment. Please try again.');
    }
  }

  Future<Apartment> joinApartment({
    required String inviteCode,
    required String userId,
  }) async {
    try {
      final code = inviteCode.trim().toUpperCase();

      final data = await _supabase.rpc('join_apartment_by_code', params: {
        'p_invite_code': code,
        'p_user_id': userId,
      });

      if (data == null) {
        throw const NotFoundException(message: 'This invite code is invalid.');
      }

      return Apartment.fromJson(Map<String, dynamic>.from(data as Map));
    } on AppException {
      rethrow;
    } catch (e) {
      _throwFromDb(e, 'Unable to join apartment. Please try again.');
    }
  }

  /// Columns every member may read. The invitation code is not among them:
  /// it comes from [fetchInviteInfo] (migration 009).
  static const apartmentColumns =
      'id, name, description, created_by, created_at, updated_at, owner_id, '
      'members_can_share_invite, invite_code_updated_at, invite_code_revoked_at';

  Future<Apartment?> fetchCurrentApartment(String userId) async {
    try {
      Map<String, dynamic>? data;
      try {
        data = await _supabase
            .from('apartment_members')
            .select('apartments($apartmentColumns)')
            .eq('user_id', userId)
            .order('joined_at', ascending: true)
            .limit(1)
            .maybeSingle();
      } on PostgrestException catch (e) {
        // Database without migration 009 (no owner_id column yet)
        if (e.code != '42703' && e.code != 'PGRST204') rethrow;
        data = await _supabase
            .from('apartment_members')
            .select('apartments(*)')
            .eq('user_id', userId)
            .order('joined_at', ascending: true)
            .limit(1)
            .maybeSingle();
      }

      if (data == null) return null;
      final apartmentData = data['apartments'];
      if (apartmentData == null) return null;
      return Apartment.fromJson(apartmentData as Map<String, dynamic>);
    } catch (e) {
      _throwFromDb(e, 'Unable to load your apartment.');
    }
  }

  Future<ApartmentMember?> fetchCurrentMembership(String userId) async {
    try {
      final data = await _supabase
          .from('apartment_members')
          .select()
          .eq('user_id', userId)
          .order('joined_at', ascending: true)
          .limit(1)
          .maybeSingle();

      if (data == null) return null;
      return ApartmentMember.fromJson(data);
    } catch (e) {
      _throwFromDb(e, 'Unable to load your apartment membership.');
    }
  }

  /// Full profile of a roommate. Only apartment admins may call this; the
  /// server checks that [userId] belongs to the caller's apartment.
  Future<RoommateProfile> fetchRoommateProfile(
    String userId, {
    String? apartmentId,
  }) async {
    try {
      final data = await _supabase.rpc(
        'get_roommate_profile',
        params: {
          'p_user_id': userId,
          if (apartmentId != null) 'p_apartment_id': apartmentId,
        },
      );
      if (data == null) {
        throw const NotFoundException(
          message: 'This person is no longer in your apartment.',
        );
      }
      return RoommateProfile.fromJson(Map<String, dynamic>.from(data as Map));
    } on AppException {
      rethrow;
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('unauthorized')) {
        throw const AppAuthException(
          message:
              'You can only view profiles of roommates in your current apartment.',
        );
      }
      _throwFromDb(e, 'Unable to load this profile.');
    }
  }

  Future<List<ApartmentMember>> fetchMembers(String apartmentId) async {
    try {
      final data = await _supabase
          .from('apartment_members')
          .select('*, profiles(id, name, avatar_url, email)')
          .eq('apartment_id', apartmentId)
          .order('joined_at', ascending: true);

      return (data as List)
          .map((m) => ApartmentMember.fromJson(m as Map<String, dynamic>))
          .toList();
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to load members.',
        originalError: e,
      );
    }
  }

  Future<void> updateApartment({
    required String apartmentId,
    required String name,
    String? description,
  }) async {
    try {
      final updated = await _supabase
          .from('apartments')
          .update({
            'name': name.trim(),
            'description': description?.trim(),
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', apartmentId)
          .select('id');

      // RLS silently filters rows the user may not update.
      if ((updated as List).isEmpty) {
        throw const AppAuthException(
          message: 'Only the apartment admin can edit these settings.',
        );
      }
    } on AppException {
      rethrow;
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to update apartment. Please try again.',
        originalError: e,
      );
    }
  }

  /// Admin only: removes a roommate and frees their upcoming laundry slots.
  Future<void> removeMember({
    required String apartmentId,
    required String userId,
  }) async {
    try {
      await _supabase.rpc('remove_apartment_member', params: {
        'p_apartment_id': apartmentId,
        'p_user_id': userId,
      });
    } catch (e) {
      _throwFromDb(e, 'Unable to remove member.');
    }
  }

  /// Admin only: generates a new unique invitation code and
  /// immediately invalidates the previous code.
  Future<Apartment> regenerateInviteCode(String apartmentId) async {
    try {
      final data = await _supabase.rpc(
        'regenerate_apartment_invite_code',
        params: {'p_apartment_id': apartmentId},
      );
      if (data == null) {
        throw const DatabaseException(
          message: 'Unable to generate a new invitation code.',
        );
      }
      return Apartment.fromJson(Map<String, dynamic>.from(data as Map));
    } on AppException {
      rethrow;
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('unauthorized')) {
        throw const AppAuthException(
          message:
              'Only the apartment administrator can manage invitation codes.',
        );
      }
      _throwFromDb(e, 'Unable to generate a new invitation code.');
    }
  }

  /// Admin only: revokes the current invitation code without removing members.
  Future<Apartment> revokeInviteCode(String apartmentId) async {
    try {
      final data = await _supabase.rpc(
        'revoke_apartment_invite_code',
        params: {'p_apartment_id': apartmentId},
      );
      if (data == null) {
        throw const DatabaseException(
          message: 'Unable to revoke the invitation code.',
        );
      }
      return Apartment.fromJson(Map<String, dynamic>.from(data as Map));
    } on AppException {
      rethrow;
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('unauthorized')) {
        throw const AppAuthException(
          message:
              'Only the apartment administrator can manage invitation codes.',
        );
      }
      _throwFromDb(e, 'Unable to revoke the invitation code.');
    }
  }

  /// The invitation code as this user may see it. Ordinary members get the
  /// code only when the apartment lets members share it.
  Future<InviteInfo> fetchInviteInfo(
    Apartment apartment, {
    required bool isAdmin,
  }) async {
    try {
      final data = await _supabase.rpc(
        'get_invite_info',
        params: {'p_apartment_id': apartment.id},
      );
      return InviteInfo.fromJson(Map<String, dynamic>.from(data as Map));
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202') {
        // Database without migration 009
        return InviteInfo.fromApartment(apartment, isAdmin: isAdmin);
      }
      _throwFromDb(e, 'Unable to load the invitation code.');
    } catch (e) {
      _throwFromDb(e, 'Unable to load the invitation code.');
    }
  }

  /// Admin only: whether ordinary members may share the invitation link.
  Future<void> setInviteSharing(String apartmentId, bool allowed) async {
    try {
      await _supabase.rpc('set_invite_sharing', params: {
        'p_apartment_id': apartmentId,
        'p_members_can_share': allowed,
      });
    } catch (e) {
      _throwFromDb(e, 'Unable to change invitation sharing.');
    }
  }

  /// Apartment name and size for a code, shown before the user confirms.
  Future<InvitePreview> previewInvite(String code) async {
    try {
      final data = await _supabase.rpc(
        'preview_invite',
        params: {'p_invite_code': code.trim().toUpperCase()},
      );
      return InvitePreview.fromJson(Map<String, dynamic>.from(data as Map));
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202') throw InvitePreviewUnavailable();
      _throwFromDb(e, 'Unable to check this invitation.');
    } catch (e) {
      _throwFromDb(e, 'Unable to check this invitation.');
    }
  }

  /// What ordinary members may do. Null when the database does not have
  /// the settings yet (migration 012 not applied): callers use defaults.
  Future<MemberPermissions?> fetchMemberPermissions(String apartmentId) async {
    try {
      final row = await _supabase
          .from('apartment_member_permissions')
          .select()
          .eq('apartment_id', apartmentId)
          .maybeSingle();
      return row == null ? null : MemberPermissions.fromJson(row);
    } on PostgrestException catch (e) {
      // Table missing before migration 012.
      if (e.code == '42P01' || e.code == 'PGRST205') return null;
      _throwFromDb(e, 'Unable to load member permissions.');
    } catch (e) {
      _throwFromDb(e, 'Unable to load member permissions.');
    }
  }

  /// Admins: switch member permissions on or off (manage_roles: main admin).
  Future<MemberPermissions> setMemberPermissions(
    String apartmentId,
    Map<MemberPermission, bool> changes,
  ) async {
    try {
      final data = await _supabase.rpc('set_member_permissions', params: {
        'p_apartment_id': apartmentId,
        'p_changes': {for (final e in changes.entries) e.key.column: e.value},
      });
      return MemberPermissions.fromJson(Map<String, dynamic>.from(data as Map));
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202') {
        throw const DatabaseException(
            message: 'Member permissions need a database update (migration 012).');
      }
      _throwFromDb(e, 'Unable to change member permissions.');
    } catch (e) {
      _throwFromDb(e, 'Unable to change member permissions.');
    }
  }

  /// Main admin (or, when allowed, other roommates): make a roommate an
  /// admin, or a regular member again.
  Future<void> setMemberRole({
    required String apartmentId,
    required String userId,
    required bool admin,
  }) async {
    try {
      await _supabase.rpc('set_member_role', params: {
        'p_apartment_id': apartmentId,
        'p_user_id': userId,
        'p_role': admin ? 'admin' : 'member',
      });
    } catch (e) {
      _throwFromDb(e, 'Unable to change this role.');
    }
  }

  /// Main admin only: hand the main-admin role to another roommate.
  Future<void> transferOwnership({
    required String apartmentId,
    required String newOwnerId,
  }) async {
    try {
      await _supabase.rpc('transfer_apartment_ownership', params: {
        'p_apartment_id': apartmentId,
        'p_new_owner': newOwnerId,
      });
    } catch (e) {
      _throwFromDb(e, 'Unable to transfer the main admin role.');
    }
  }

  /// Apartment activity (role changes, members, invitations, moderation).
  Future<List<ApartmentActivity>> fetchActivity(String apartmentId) async {
    try {
      final data = await _supabase
          .from('apartment_activity')
          .select()
          .eq('apartment_id', apartmentId)
          .order('created_at', ascending: false)
          .limit(100);
      return (data as List)
          .map((e) => ApartmentActivity.fromJson(e as Map<String, dynamic>))
          .toList();
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST205' || e.code == '42P01') return const [];
      _throwFromDb(e, 'Unable to load activity.');
    } catch (e) {
      _throwFromDb(e, 'Unable to load activity.');
    }
  }

  /// Leaves the current apartment. If the user is the only admin, the
  /// longest-standing roommate becomes admin; if nobody is left, the
  /// apartment is deleted.
  Future<void> leaveApartment() async {
    try {
      await _supabase.rpc('leave_apartment');
    } catch (e) {
      _throwFromDb(e, 'Unable to leave apartment. Please try again.');
    }
  }
}
