import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/apartment/presentation/invite_share.dart';
import '../../features/auth/domain/auth_providers.dart';
import '../../features/roommates/presentation/roommates_screen.dart';
import '../../features/settings/presentation/activity_screen.dart';
import 'providers.dart';

/// Keeps apartment-wide data fresh without reloading: people joining or
/// leaving, role and ownership changes, invitation changes. Watch it once
/// near the root of the app.
final realtimeSyncProvider = Provider<void>((ref) {
  final userId = ref.watch(currentUserIdProvider);
  final apartmentId =
      ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  if (userId == null || apartmentId == null) return;

  final client = ref.watch(supabaseClientProvider);
  Timer? debounce;

  // Several rows can change at once (e.g. a hand-over of ownership).
  void refresh({bool membership = false}) {
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 400), () {
      ref.invalidate(roommatesProvider);
      ref.invalidate(inviteInfoProvider);
      ref.invalidate(apartmentActivityProvider);
      if (membership) invalidateApartmentData(ref.invalidate);
    });
  }

  final filter = PostgresChangeFilter(
    type: PostgresChangeFilterType.eq,
    column: 'apartment_id',
    value: apartmentId,
  );

  final channel = client
      .channel(
          'apartment-sync:$apartmentId:${DateTime.now().microsecondsSinceEpoch}')
      .onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'apartment_members',
        filter: filter,
        callback: (_) => refresh(),
      )
      .onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'apartment_members',
        filter: filter,
        // Role changes affect what this user may do
        callback: (p) => refresh(membership: p.newRecord['user_id'] == userId),
      )
      .onPostgresChanges(
        // Realtime cannot filter deletions; they carry only the row id
        event: PostgresChangeEvent.delete,
        schema: 'public',
        table: 'apartment_members',
        callback: (_) => refresh(),
      )
      .onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'apartment_activity',
        filter: filter,
        callback: (p) {
          final action = p.newRecord['action'];
          refresh(
            membership: action == 'ownership_transferred' ||
                action == 'admin_promoted' ||
                action == 'admin_demoted' ||
                action == 'invite_sharing_changed',
          );
        },
      )
      .subscribe();

  ref.onDispose(() {
    debounce?.cancel();
    client.removeChannel(channel);
  });
});
