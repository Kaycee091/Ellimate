import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../roommates/presentation/roommates_screen.dart';

final apartmentActivityProvider =
    FutureProvider.autoDispose<List<ApartmentActivity>>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return const [];
  return ref.read(apartmentRepositoryProvider).fetchActivity(apartment.id);
});

/// Apartment history: role changes, members, invitations and moderation.
class ActivityScreen extends ConsumerWidget {
  const ActivityScreen({super.key});

  IconData _icon(String action) {
    switch (action) {
      case 'member_joined':
        return Icons.person_add_alt_1_rounded;
      case 'member_left':
      case 'member_removed':
        return Icons.person_remove_alt_1_rounded;
      case 'admin_promoted':
      case 'admin_demoted':
        return Icons.admin_panel_settings_rounded;
      case 'ownership_transferred':
        return Icons.workspace_premium_rounded;
      case 'invite_regenerated':
      case 'invite_revoked':
      case 'invite_sharing_changed':
        return Icons.vpn_key_rounded;
      case 'member_permissions_changed':
        return Icons.tune_rounded;
      default:
        return Icons.delete_outline_rounded;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(apartmentActivityProvider);
    final members = ref.watch(roommatesProvider).valueOrNull ?? const [];
    final me = ref.watch(currentUserIdProvider);

    String name(String? id) {
      if (id == null) return 'ElliMate';
      if (id == me) return 'You';
      for (final m in members) {
        if (m.userId == id) return m.profile?.name ?? 'A roommate';
      }
      return 'A former roommate';
    }

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('Activity history', style: AppTypography.sectionHeading),
      ),
      body: async.when(
        loading: () => const ElliMateLoading(),
        error: (_, __) => ElliMateErrorState(
          message: 'Unable to load activity.',
          onRetry: () => ref.invalidate(apartmentActivityProvider),
        ),
        data: (items) => items.isEmpty
            ? const ElliMateEmptyState(
                icon: Icons.history_rounded,
                title: 'Nothing yet',
                subtitle:
                    'Role changes, new roommates and invitation changes appear here.',
              )
            : RefreshIndicator(
                color: AppColors.primaryCoral,
                onRefresh: () async =>
                    ref.invalidate(apartmentActivityProvider),
                child: ListView.separated(
                  padding: const EdgeInsets.all(20),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final a = items[i];
                    return Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.cardSurface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.lightBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(_icon(a.action), color: AppColors.primaryNavy),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(a.describe(name),
                                    style: AppTypography.bodySemiBold),
                                const SizedBox(height: 2),
                                Text(
                                  DateFormat('d MMM yyyy, h:mm a')
                                      .format(a.createdAt),
                                  style: AppTypography.caption,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
      ),
    );
  }
}
