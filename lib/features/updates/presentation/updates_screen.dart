import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../core/utils/date_time_utils.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment_update.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../../shared/widgets/digital_time_picker.dart';
import '../../../shared/models/member_permissions.dart';

final updatesProvider = FutureProvider<List<ApartmentUpdate>>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return [];

  // Reload when an admin posts or deletes an update.
  final client = ref.read(supabaseClientProvider);
  final channel = client
      .channel('updates:${apartment.id}')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'apartment_updates',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'apartment_id',
          value: apartment.id,
        ),
        callback: (_) => ref.invalidateSelf(),
      )
      .subscribe();
  ref.onDispose(() => client.removeChannel(channel));

  return ref.read(updatesRepositoryProvider).fetchUpdates(
        apartmentId: apartment.id,
      );
});

class UpdatesScreen extends ConsumerWidget {
  const UpdatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final updatesAsync = ref.watch(updatesProvider);
    // Admins, or members when an admin allows it.
    final canPost = ref.watch(canDoProvider(MemberPermission.postUpdates));

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child:
                  Text('Apartment Updates', style: AppTypography.screenHeading),
            ),
            Expanded(
              child: updatesAsync.when(
                loading: () => const ElliMateLoading(),
                error: (e, _) => ElliMateErrorState(
                  message: 'Unable to load updates.',
                  onRetry: () => ref.invalidate(updatesProvider),
                ),
                data: (updates) => RefreshIndicator(
                  color: AppColors.primaryCoral,
                  onRefresh: () async => ref.invalidate(updatesProvider),
                  child: updates.isEmpty
                      ? ElliMateEmptyState(
                          icon: Icons.campaign_rounded,
                          title: 'No apartment updates yet',
                          subtitle: canPost
                              ? 'Post the first update for your roommates.'
                              : 'Your admin will post updates here.',
                          actionLabel: canPost ? 'New Update' : null,
                          onAction: canPost
                              ? () => context.push('/updates/create')
                              : null,
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(20, 12, 20, 80),
                          itemCount: updates.length,
                          itemBuilder: (context, i) =>
                              _UpdateCard(update: updates[i]),
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: canPost
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/updates/create'),
              backgroundColor: AppColors.primaryCoral,
              foregroundColor: AppColors.white,
              icon: const Icon(Icons.add_rounded),
              label: Text(
                'New Update',
                style:
                    AppTypography.bodySemiBold.copyWith(color: AppColors.white),
              ),
            )
          : null,
    );
  }
}

class _UpdateCard extends ConsumerWidget {
  const _UpdateCard({required this.update});
  final ApartmentUpdate update;

  void _showDetails(BuildContext context, WidgetRef ref) {
    final canDelete =
        ref.readCanChange(MemberPermission.postUpdates, update.createdBy);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${update.category.icon}  ${update.category.displayName}',
                  style: AppTypography.small),
              const SizedBox(height: 8),
              Text(update.title, style: AppTypography.sectionHeading),
              const SizedBox(height: 4),
              Text(
                '${update.creatorName ?? 'Roommate'} · ${DateTimeUtils.formatRelative(update.createdAt)}',
                style: AppTypography.caption,
              ),
              if (update.scheduledAt != null) ...[
                const SizedBox(height: 8),
                Text('Scheduled: ${formatDateTime12(update.scheduledAt!)}',
                    style: AppTypography.small),
              ],
              const SizedBox(height: 16),
              Text(update.description, style: AppTypography.body),
              if (canDelete) ...[
                const SizedBox(height: 24),
                TextButton.icon(
                  onPressed: () async {
                    Navigator.pop(sheetContext);
                    await _confirmDelete(context, ref);
                  },
                  icon: const Icon(Icons.delete_outline_rounded,
                      color: AppColors.error),
                  label: const Text('Delete update',
                      style: TextStyle(color: AppColors.error)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete update?'),
        content: const Text('Roommates will no longer see this announcement.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child:
                const Text('Delete', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(updatesRepositoryProvider).deleteUpdate(update.id);
      ref.invalidate(updatesProvider);
    } on AppException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Color get _categoryColor {
    switch (update.category) {
      case UpdateCategory.maintenance:
        return AppColors.warning;
      case UpdateCategory.water:
        return AppColors.blue;
      case UpdateCategory.electricity:
        return AppColors.purple;
      case UpdateCategory.cleaning:
        return AppColors.success;
      case UpdateCategory.security:
        return AppColors.error;
      case UpdateCategory.parcel:
        return AppColors.primaryCoral;
      case UpdateCategory.visitor:
        return AppColors.primaryNavy;
      case UpdateCategory.event:
        return AppColors.purple;
      default:
        return AppColors.secondaryText;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categoryColor = _categoryColor;

    return GestureDetector(
      onTap: () => _showDetails(context, ref),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.cardSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.lightBorder),
          boxShadow: AppColors.cardShadow,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: categoryColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Center(
                child: Text(
                  update.category.icon,
                  style: const TextStyle(fontSize: 22),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(update.title,
                            style: AppTypography.bodySemiBold),
                      ),
                      Text(
                        DateTimeUtils.formatRelative(update.createdAt),
                        style: AppTypography.caption,
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    update.description,
                    style: AppTypography.small,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (update.scheduledAt != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        const Icon(Icons.schedule_rounded,
                            size: 12, color: AppColors.secondaryText),
                        const SizedBox(width: 4),
                        Text(
                          formatDateTime12(update.scheduledAt!),
                          style: AppTypography.caption,
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: categoryColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      update.category.displayName,
                      style: AppTypography.caption.copyWith(
                        color: categoryColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
