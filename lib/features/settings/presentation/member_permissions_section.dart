import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../shared/models/member_permissions.dart';
import '../../auth/domain/auth_providers.dart';

/// "Member permissions" in Apartment settings: what regular members may do.
/// Admins switch each one on or off (role management: main admin only);
/// members see the current settings read-only. The database enforces them.
class MemberPermissionsSection extends ConsumerStatefulWidget {
  const MemberPermissionsSection({super.key, required this.apartmentId});
  final String apartmentId;

  @override
  ConsumerState<MemberPermissionsSection> createState() =>
      _MemberPermissionsSectionState();
}

class _MemberPermissionsSectionState extends ConsumerState<MemberPermissionsSection> {
  /// Shown while a change is being saved, so the switch moves at once.
  final Map<MemberPermission, bool> _pending = {};

  Future<void> _set(MemberPermission p, bool value) async {
    setState(() => _pending[p] = value);
    try {
      await ref
          .read(apartmentRepositoryProvider)
          .setMemberPermissions(widget.apartmentId, {p: value});
      ref.invalidate(memberPermissionsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${p.label}: ${value ? 'allowed for members' : 'admins only'}'),
          duration: const Duration(seconds: 2),
        ));
      }
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _pending.remove(p));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = ref.watch(isAdminProvider);
    final isMainAdmin = ref.watch(isMainAdminProvider);
    final async = ref.watch(memberPermissionsProvider);
    final perms = async.valueOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Member permissions', style: AppTypography.sectionHeading),
        const SizedBox(height: 4),
        Text(
          isAdmin
              ? 'Choose what regular members may do. Admins can always do all of it. '
                  'Turning something off stops new actions and keeps what already exists.'
              : 'What regular members may do in this apartment. Only admins can change this.',
          style: AppTypography.small.copyWith(color: AppColors.secondaryText),
        ),
        const SizedBox(height: 8),
        if (perms == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: AppColors.cardSurface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.lightBorder),
            ),
            child: Column(
              children: [
                for (final p in MemberPermission.values) ...[
                  if (p != MemberPermission.values.first)
                    const Divider(height: 1, indent: 16, color: AppColors.lightBorder),
                  _toggle(p, perms, isAdmin: isAdmin, isMainAdmin: isMainAdmin),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _toggle(MemberPermission p, MemberPermissions perms,
      {required bool isAdmin, required bool isMainAdmin}) {
    final mainAdminOnly = p == MemberPermission.manageRoles;
    final canEdit = isAdmin && (!mainAdminOnly || isMainAdmin) && !_pending.containsKey(p);
    final value = _pending[p] ?? perms.allows(p);
    return SwitchListTile.adaptive(
      value: value,
      onChanged: canEdit ? (v) => _set(p, v) : null,
      title: Text(p.label, style: AppTypography.bodySemiBold),
      subtitle: Text(
        mainAdminOnly && isAdmin && !isMainAdmin
            ? '${p.description} Only the main admin can change this.'
            : p.description,
        style: AppTypography.small,
      ),
    );
  }
}
