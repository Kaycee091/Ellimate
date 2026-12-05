import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../core/security/app_lock_controller.dart';

/// The invitation code as the signed-in user may see it. Auto-disposed so
/// every screen that shows it asks the server again: a member never keeps a
/// stale "ask an admin" (or a stale code) after an admin changes sharing.
final inviteInfoProvider =
    FutureProvider.autoDispose<InviteInfo?>((ref) async {
  final apartment = await ref.watch(currentApartmentProvider.future);
  if (apartment == null) return null;
  final isAdmin = ref.watch(isAdminProvider);
  return ref
      .read(apartmentRepositoryProvider)
      .fetchInviteInfo(apartment, isAdmin: isAdmin);
});

/// Clickable invitation link, or null while no verified domain is set up.
///
/// Custom-scheme links (ellimate://…) are not clickable in most messaging
/// apps, so they are never shared. Once a domain serves
/// /.well-known/assetlinks.json (and apple-app-site-association), build with
/// --dart-define=INVITE_LINK_HOST=your.domain and invitations carry
/// https://your.domain/join?code=… instead (see web_link/README.md).
String? inviteLink(String code, {String host = AppConstants.inviteLinkHost}) {
  final h = host.trim();
  if (h.isEmpty) return null;
  return Uri(
    scheme: 'https',
    host: h,
    path: '/join',
    queryParameters: {'code': code},
  ).toString();
}

/// Short text sent through the share sheet.
String inviteMessage(
  String apartmentName,
  String code, {
  String host = AppConstants.inviteLinkHost,
}) {
  final link = inviteLink(code, host: host);
  if (link != null) {
    return 'Join "$apartmentName" on ${AppConstants.appName}: $link\n'
        'Or enter code $code under "Join apartment".';
  }
  return 'Join "$apartmentName" on ${AppConstants.appName}.\n'
      'Invitation code: $code\n'
      'Open ${AppConstants.appName}, tap "Join apartment" and enter the code.';
}

/// Opens the phone's native share sheet (messaging, email, social apps…).
Future<void> shareInvite(
  BuildContext context, {
  required String apartmentName,
  required String code,
}) async {
  final box = context.findRenderObject() as RenderBox?;
  try {
    await AppLockController.whileSuspended(() => SharePlus.instance.share(
          ShareParams(
            text: inviteMessage(apartmentName, code),
            subject: 'Join $apartmentName on ${AppConstants.appName}',
            sharePositionOrigin:
                box != null ? box.localToGlobal(Offset.zero) & box.size : null,
          ),
        ));
  } catch (_) {
    // No share target available (e.g. some desktop browsers): copy instead.
    await Clipboard.setData(
        ClipboardData(text: inviteMessage(apartmentName, code)));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Invitation copied to the clipboard.')),
      );
    }
  }
}

/// Invitation card: code, status, last change, copy/share and (for
/// admins) generate / revoke.
class InviteCodeCard extends StatelessWidget {
  const InviteCodeCard({
    super.key,
    required this.apartment,
    required this.info,
    required this.isBusy,
    this.onRegenerate,
    this.onRevoke,
  });

  final Apartment apartment;
  final InviteInfo info;
  final bool isBusy;
  final VoidCallback? onRegenerate;
  final VoidCallback? onRevoke;

  @override
  Widget build(BuildContext context) {
    final active = info.active;
    final code = info.code;
    final dateFmt = DateFormat('d MMM yyyy, h:mm a');

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: active
              ? const [AppColors.blue, AppColors.purple]
              : [AppColors.secondaryText, AppColors.primaryNavy],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                info.canManage ? 'Invitation code' : 'Invite roommates',
                style: AppTypography.small.copyWith(
                  color: AppColors.white.withValues(alpha: 0.9),
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  active ? 'Active' : 'Revoked',
                  style: AppTypography.caption.copyWith(
                    color: AppColors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (active && code != null) ...[
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    code,
                    style: AppTypography.display.copyWith(
                      color: AppColors.white,
                      letterSpacing: 5,
                      fontSize: 26,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Copy invitation code',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: code));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Invitation code copied!')),
                    );
                  },
                  icon: const Icon(Icons.copy_rounded, color: AppColors.white),
                ),
                Builder(
                  builder: (btnContext) => IconButton(
                    tooltip: 'Share invitation',
                    onPressed: () => shareInvite(btnContext,
                        apartmentName: apartment.name, code: code),
                    icon:
                        const Icon(Icons.share_rounded, color: AppColors.white),
                  ),
                ),
              ],
            ),
            if (info.updatedAt != null)
              Text(
                'Last generated: ${dateFmt.format(info.updatedAt!.toLocal())}',
                style: AppTypography.caption.copyWith(
                  color: AppColors.white.withValues(alpha: 0.8),
                ),
              ),
            const SizedBox(height: 4),
            Text(
              'Share the invitation so roommates can join. Nobody joins '
              'without confirming first.',
              style: AppTypography.caption.copyWith(
                color: AppColors.white.withValues(alpha: 0.72),
              ),
            ),
          ] else if (active) ...[
            Text(
              'Ask an admin for the invitation',
              style:
                  AppTypography.sectionHeading.copyWith(color: AppColors.white),
            ),
            const SizedBox(height: 4),
            Text(
              'Only admins can share the invitation in this apartment.',
              style: AppTypography.caption.copyWith(
                color: AppColors.white.withValues(alpha: 0.8),
              ),
            ),
          ] else ...[
            Text(
              'No active invitation code',
              style:
                  AppTypography.sectionHeading.copyWith(color: AppColors.white),
            ),
            const SizedBox(height: 4),
            Text(
              info.revokedAt != null
                  ? 'Revoked on ${dateFmt.format(info.revokedAt!.toLocal())}. Existing members are not affected.'
                  : 'This apartment has no active invitation code.',
              style: AppTypography.caption.copyWith(
                color: AppColors.white.withValues(alpha: 0.8),
              ),
            ),
          ],
          if (info.canManage) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                ElevatedButton.icon(
                  onPressed: isBusy ? null : onRegenerate,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.white,
                    foregroundColor: AppColors.primaryNavy,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                  ),
                  icon: isBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(active ? 'Generate new code' : 'Generate code'),
                ),
                if (active)
                  OutlinedButton.icon(
                    onPressed: isBusy ? null : onRevoke,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.white,
                      side: BorderSide(
                          color: AppColors.white.withValues(alpha: 0.7)),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                    ),
                    icon: const Icon(Icons.block_rounded, size: 18),
                    label: const Text('Revoke code'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
