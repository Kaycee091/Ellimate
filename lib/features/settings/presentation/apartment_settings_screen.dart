import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../apartment/presentation/invite_share.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../../../shared/widgets/ellimate_text_field.dart';
import '../../../shared/widgets/ellimate_states.dart';
import 'member_permissions_section.dart';
import '../../../core/services/realtime_sync.dart' show invalidateApartmentScoped;

class ApartmentSettingsScreen extends ConsumerStatefulWidget {
  const ApartmentSettingsScreen({super.key});

  @override
  ConsumerState<ApartmentSettingsScreen> createState() =>
      _ApartmentSettingsScreenState();
}

class _ApartmentSettingsScreenState
    extends ConsumerState<ApartmentSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();
  bool _isLoading = false;
  bool _isLeaving = false;
  bool _isManagingCode = false;
  bool _isSavingSharing = false;
  bool _initialized = false;
  String? _errorMessage;

  void _initFromApartment() {
    final apt = ref.read(currentApartmentProvider).value;
    if (apt != null && !_initialized) {
      _nameController.text = apt.name;
      _descriptionController.text = apt.description ?? '';
      _initialized = true;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_isLoading) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final apartment = ref.read(currentApartmentProvider).value;
      if (apartment == null) {
        throw const DatabaseException(message: 'Apartment not found.');
      }

      await ref.read(apartmentRepositoryProvider).updateApartment(
            apartmentId: apartment.id,
            name: _nameController.text,
            description: _descriptionController.text.isEmpty
                ? null
                : _descriptionController.text,
          );

      ref.invalidate(currentApartmentProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Apartment settings saved!')),
        );
      }
    } on AppException catch (e) {
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _confirmLeave() async {
    final isAdmin = ref.read(isAdminProvider);
    final apartment = ref.read(currentApartmentProvider).value;
    final isOwner =
        apartment?.isOwner(ref.read(currentUserIdProvider)) ?? false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave apartment?'),
        content: Text(
          'You will lose access to this apartment\'s chat, laundry schedule and updates. '
          'Your upcoming laundry bookings will be cancelled.'
          '${isOwner ? '\n\nYou are the main admin: the longest-serving admin (or, if there is none, the longest-serving roommate) takes over. To choose who, transfer the role first from Roommates. If you are the last member, the apartment is deleted.' : isAdmin ? '\n\nIf you are the last member, the apartment is deleted.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child:
                const Text('Leave', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isLeaving = true);
    try {
      await ref.read(apartmentRepositoryProvider).leaveApartment();
      // Nothing of the old apartment may remain cached.
      invalidateApartmentScoped(ref.invalidate);
      if (mounted) context.go('/apartment/setup');
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    } finally {
      if (mounted) setState(() => _isLeaving = false);
    }
  }

  Future<void> _toggleSharing(Apartment apartment, bool allowed) async {
    setState(() => _isSavingSharing = true);
    try {
      await ref
          .read(apartmentRepositoryProvider)
          .setInviteSharing(apartment.id, allowed);
      ref.invalidate(inviteInfoProvider);
      ref.invalidate(currentApartmentProvider);
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _isSavingSharing = false);
    }
  }

  Future<void> _confirmRegenerateCode(Apartment apartment) async {
    final info = ref.read(inviteInfoProvider).valueOrNull;
    final hasActive = info?.active ?? apartment.hasActiveInviteCode;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          hasActive
              ? 'Generate new invitation code?'
              : 'Generate invitation code?',
        ),
        content: Text(
          hasActive
              ? 'The current invitation code${info?.code != null ? ' (${info!.code})' : ''} and links that use it will stop working immediately. Existing apartment members will not be affected.'
              : 'A new invitation code will be generated so roommates can join this apartment.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Generate New Code'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isManagingCode = true);
    try {
      await ref
          .read(apartmentRepositoryProvider)
          .regenerateInviteCode(apartment.id);
      ref.invalidate(currentApartmentProvider);
      ref.invalidate(inviteInfoProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('New invitation code generated!'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isManagingCode = false);
    }
  }

  Future<void> _confirmRevokeCode(Apartment apartment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Revoke invitation code?'),
        content: const Text(
          'The current invitation code will stop working immediately and nobody can join using it until you generate a new code. Existing members will remain in the apartment.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Revoke Code',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isManagingCode = true);
    try {
      await ref
          .read(apartmentRepositoryProvider)
          .revokeInviteCode(apartment.id);
      ref.invalidate(currentApartmentProvider);
      ref.invalidate(inviteInfoProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Invitation code revoked.')),
        );
      }
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isManagingCode = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = ref.watch(isAdminProvider);
    final apartmentAsync = ref.watch(currentApartmentProvider);
    final infoAsync = ref.watch(inviteInfoProvider);
    final info = infoAsync.valueOrNull;

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('Apartment Settings', style: AppTypography.sectionHeading),
      ),
      body: apartmentAsync.when(
        loading: () => const ElliMateLoading(),
        error: (_, __) =>
            const ElliMateErrorState(message: 'Unable to load apartment.'),
        data: (apartment) {
          _initFromApartment();
          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Invitation Code Management
                if (apartment != null && info == null && infoAsync.isLoading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (apartment != null && info == null && infoAsync.hasError)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.error_outline_rounded,
                        color: AppColors.error),
                    title: Text('Unable to load the invitation',
                        style: AppTypography.bodySemiBold),
                    trailing: TextButton(
                      onPressed: () => ref.invalidate(inviteInfoProvider),
                      child: const Text('Retry'),
                    ),
                  ),
                if (apartment != null && info != null) ...[
                  InviteCodeCard(
                    apartment: apartment,
                    info: info,
                    isBusy: _isManagingCode,
                    onRegenerate: () => _confirmRegenerateCode(apartment),
                    onRevoke: () => _confirmRevokeCode(apartment),
                  ),
                  if (info.canManage) ...[
                    const SizedBox(height: 8),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      value: info.membersCanShare,
                      onChanged: _isSavingSharing
                          ? null
                          : (v) => _toggleSharing(apartment, v),
                      title: Text('Members can share the invitation',
                          style: AppTypography.bodySemiBold),
                      subtitle: Text(
                        'When off, only admins see and share the code.',
                        style: AppTypography.small,
                      ),
                    ),
                  ],
                ],
                if (apartment != null) ...[
                  const SizedBox(height: 16),
                  MemberPermissionsSection(apartmentId: apartment.id),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.history_rounded,
                        color: AppColors.primaryNavy),
                    title: Text('Activity history',
                        style: AppTypography.bodySemiBold),
                    subtitle: Text('Roles, members, invitations, moderation',
                        style: AppTypography.small),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/settings/apartment/activity'),
                  ),
                  const SizedBox(height: 20),
                ],

                if (isAdmin) ...[
                  Text('Edit Apartment', style: AppTypography.sectionHeading),
                  const SizedBox(height: 16),
                  Form(
                    key: _formKey,
                    child: Column(
                      children: [
                        ElliMateTextField(
                          label: 'Apartment name',
                          controller: _nameController,
                          textCapitalization: TextCapitalization.words,
                          prefixIcon: Icons.apartment_rounded,
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) {
                              return 'Name is required';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),
                        ElliMateTextField(
                          label: 'Description (optional)',
                          controller: _descriptionController,
                          maxLines: 3,
                          textCapitalization: TextCapitalization.sentences,
                        ),
                        if (_errorMessage != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.error.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(_errorMessage!,
                                style: AppTypography.small
                                    .copyWith(color: AppColors.error)),
                          ),
                        ],
                        const SizedBox(height: 24),
                        ElliMateButton(
                          label: 'Save Changes',
                          onPressed: _save,
                          isLoading: _isLoading,
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.cardSurface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.lightBorder),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.info_outline_rounded,
                            color: AppColors.secondaryText, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Only apartment admins can edit apartment settings.',
                            style: AppTypography.small,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                if (apartment != null) ...[
                  const SizedBox(height: 32),
                  const Divider(),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _isLeaving ? null : _confirmLeave,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.error,
                        side: const BorderSide(color: AppColors.error),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      icon: _isLeaving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.logout_rounded),
                      label: const Text('Leave apartment'),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}
