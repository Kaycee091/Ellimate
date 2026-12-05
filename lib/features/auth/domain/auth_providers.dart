import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/services/providers.dart';
import '../../../shared/models/user_profile.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/models/member_permissions.dart';

// Auth state provider
final authStateProvider = StreamProvider<AuthState>((ref) {
  return ref.watch(authRepositoryProvider).authStateChanges;
});

// Current user provider
final currentUserProvider = Provider<User?>((ref) {
  final authState = ref.watch(authStateProvider);
  return authState.when(
    data: (state) => state.session?.user,
    loading: () => Supabase.instance.client.auth.currentUser,
    error: (_, __) => Supabase.instance.client.auth.currentUser,
  );
});

/// The signed-in user's id. Only changes on sign-in / sign-out / account
/// switch — NOT on hourly token refreshes — so data providers that depend on
/// it don't needlessly reload (and flash a spinner) every time the JWT renews.
final currentUserIdProvider = Provider<String?>((ref) {
  return ref.watch(currentUserProvider.select((user) => user?.id));
});

// Current profile provider
final currentProfileProvider = FutureProvider<UserProfile?>((ref) async {
  final userId = ref.watch(currentUserIdProvider);
  if (userId == null) return null;
  return ref.read(profileRepositoryProvider).fetchProfile(userId);
});

// Current membership provider
final currentMembershipProvider = FutureProvider<ApartmentMember?>((ref) async {
  final userId = ref.watch(currentUserIdProvider);
  if (userId == null) return null;
  return ref.read(apartmentRepositoryProvider).fetchCurrentMembership(userId);
});

// Current apartment provider
final currentApartmentProvider = FutureProvider<Apartment?>((ref) async {
  final userId = ref.watch(currentUserIdProvider);
  if (userId == null) return null;
  return ref.read(apartmentRepositoryProvider).fetchCurrentApartment(userId);
});

// Is admin provider
final isAdminProvider = Provider<bool>((ref) {
  final membership = ref.watch(currentMembershipProvider);
  return membership.when(
    data: (m) => m?.role == 'admin',
    loading: () => false,
    error: (_, __) => false,
  );
});

/// Call after anything that changes which apartment the user belongs to
/// (create, join, leave, removed) so every screen reloads fresh data.
/// Usage: `invalidateApartmentData(ref.invalidate)`.
void invalidateApartmentData(void Function(ProviderOrFamily) invalidate) {
  invalidate(currentMembershipProvider);
  invalidate(currentApartmentProvider);
  invalidate(currentProfileProvider);
}

/// What ordinary members may do in the current apartment (migration 012).
/// Reloads as soon as an admin changes a setting. Defaults (admin-only
/// creation, meetings open to all) when the settings cannot be loaded; the
/// database enforces the real rules either way.
final memberPermissionsProvider = StreamProvider<MemberPermissions>((ref) {
  final apartmentId =
      ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  final controller = StreamController<MemberPermissions>();
  if (apartmentId == null) {
    controller.add(MemberPermissions.defaults);
    ref.onDispose(controller.close);
    return controller.stream;
  }
  final repo = ref.read(apartmentRepositoryProvider);
  final client = ref.read(supabaseClientProvider);
  var loaded = false;

  Future<void> load() async {
    try {
      final p = await repo.fetchMemberPermissions(apartmentId);
      if (controller.isClosed) return;
      controller.add(p ?? MemberPermissions.defaults);
      loaded = true;
    } catch (_) {
      if (!loaded && !controller.isClosed) {
        controller.add(MemberPermissions.defaults);
      }
    }
  }

  final channel = client
      .channel('member-permissions:$apartmentId:${DateTime.now().microsecondsSinceEpoch}')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'apartment_member_permissions',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'apartment_id',
          value: apartmentId,
        ),
        callback: (_) => load(),
      )
      .subscribe();
  load();
  ref.onDispose(() {
    client.removeChannel(channel);
    controller.close();
  });
  return controller.stream;
});

/// Whether the current user may do this now (admins always).
final canDoProvider = Provider.family<bool, MemberPermission>((ref, p) {
  final isAdmin = ref.watch(isAdminProvider);
  final perms =
      ref.watch(memberPermissionsProvider).valueOrNull ?? MemberPermissions.defaults;
  return perms.may(p, isAdmin: isAdmin);
});

/// Whether the current user is the apartment's main admin.
final isMainAdminProvider = Provider<bool>((ref) {
  final me = ref.watch(currentUserIdProvider);
  final apartment = ref.watch(currentApartmentProvider).valueOrNull;
  return apartment?.isOwner(me) ?? false;
});

extension MemberPermissionRef on WidgetRef {
  /// Same as [canChange], for callbacks (reads without listening).
  bool readCanChange(MemberPermission p, String? createdBy) {
    final perms =
        read(memberPermissionsProvider).valueOrNull ?? MemberPermissions.defaults;
    return perms.mayChange(p,
        isAdmin: read(isAdminProvider),
        me: read(currentUserIdProvider),
        createdBy: createdBy);
  }

  /// Whether the current user may change an item [createdBy] made: admins
  /// always; members their own, while the permission is on.
  bool canChange(MemberPermission p, String? createdBy) {
    final perms =
        watch(memberPermissionsProvider).valueOrNull ?? MemberPermissions.defaults;
    return perms.mayChange(p,
        isAdmin: watch(isAdminProvider),
        me: watch(currentUserIdProvider),
        createdBy: createdBy);
  }
}
