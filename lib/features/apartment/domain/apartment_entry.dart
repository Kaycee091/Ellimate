import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/realtime_sync.dart';
import '../../../shared/models/apartment.dart';
import '../../auth/domain/auth_providers.dart';

/// Call once the server has confirmed the user's new membership (created or
/// joined an apartment). Drops every cached view of the previous state
/// (including "no apartment" and any other apartment's data), then waits
/// for the new apartment to load, so Home opens straight on it. The
/// apartment Realtime channel follows the new apartment id by itself.
///
/// Returns null when the apartment could not be loaded (e.g. the network
/// dropped right after joining): Home then shows its retry state.
Future<Apartment?> enterNewApartment(
  void Function(ProviderOrFamily) invalidate,
  Future<Apartment?> Function() loadApartment,
) async {
  invalidateApartmentScoped(invalidate);
  try {
    return await loadApartment();
  } catch (_) {
    return null;
  }
}

/// [enterNewApartment] for a screen.
Future<Apartment?> enterNewApartmentWith(WidgetRef ref) => enterNewApartment(
      ref.invalidate,
      () async {
        // Wait for the membership too: role-dependent screens read it.
        final results = await Future.wait([
          ref.read(currentApartmentProvider.future),
          ref.read(currentMembershipProvider.future),
        ]);
        return results.first as Apartment?;
      },
    );
