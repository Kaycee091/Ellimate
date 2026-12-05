import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/user_profile.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../../../shared/widgets/ellimate_text_field.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../../core/security/app_lock_controller.dart';

class AccountDetailsScreen extends ConsumerStatefulWidget {
  const AccountDetailsScreen({super.key});

  @override
  ConsumerState<AccountDetailsScreen> createState() =>
      _AccountDetailsScreenState();
}

class _AccountDetailsScreenState extends ConsumerState<AccountDetailsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _bioController = TextEditingController();
  String _phoneVisibility = 'admins';
  String _emailVisibility = 'members';
  String _bioVisibility = 'members';
  bool _isLoading = false;
  bool _isUploadingImage = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  void _loadProfile() {
    final profile = ref.read(currentProfileProvider).value;
    if (profile != null) {
      _nameController.text = profile.name;
    }
    final userId = ref.read(currentUserProvider)?.id;
    if (userId != null) {
      ref
          .read(profileRepositoryProvider)
          .fetchContactSettings(userId)
          .then((s) {
        if (!mounted) return;
        setState(() {
          if (_phoneController.text.isEmpty && s['phone'] != null) {
            _phoneController.text = s['phone']!;
          }
          if (_bioController.text.isEmpty && s['bio'] != null) {
            _bioController.text = s['bio']!;
          }
          if (s['phone_visibility'] != null) {
            _phoneVisibility = s['phone_visibility']!;
          }
          if (s['email_visibility'] != null) {
            _emailVisibility = s['email_visibility']!;
          }
          if (s['bio_visibility'] != null) {
            _bioVisibility = s['bio_visibility']!;
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _bioController.dispose();
    super.dispose();
  }

  Future<void> _saveProfile() async {
    if (!_formKey.currentState!.validate()) return;
    if (_isLoading) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final user = ref.read(currentUserProvider);
      if (user == null) {
        throw const AppAuthException(message: 'Not authenticated.');
      }

      await ref.read(profileRepositoryProvider).updateProfile(
            userId: user.id,
            name: _nameController.text,
          );

      await ref.read(profileRepositoryProvider).saveContactSettings(
            userId: user.id,
            phone: _phoneController.text,
            bio: _bioController.text,
            phoneVisibility: _phoneVisibility,
            bioVisibility: _bioVisibility,
            emailVisibility: _emailVisibility,
          );

      ref.invalidate(currentProfileProvider);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile updated successfully!')),
        );
      }
    } on AppException catch (e) {
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _pickImage() async {
    final user = ref.read(currentUserProvider);
    if (user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please log in to update your photo.')),
      );
      return;
    }

    try {
      final picker = ImagePicker();
      final image =
          await AppLockController.whileSuspended(() => picker.pickImage(
                source: ImageSource.gallery,
                maxWidth: 800,
                maxHeight: 800,
                imageQuality: 85,
              ));
      if (image == null) return;

      setState(() {
        _isUploadingImage = true;
        _errorMessage = null;
      });

      await ref.read(profileRepositoryProvider).uploadProfileImage(
            userId: user.id,
            image: image,
          );
      ref.invalidate(currentProfileProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Profile photo updated successfully!'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } on AppException catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.message);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = 'Failed to upload photo: $e');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to upload photo: $e'),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploadingImage = false);
    }
  }

  void _confirmDeleteAccount() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Account?'),
        content: const Text(
          'This action is permanent and cannot be undone. '
          'Your account and all your data will be removed from ElliMate.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await ref.read(authRepositoryProvider).deleteAccount();
                if (mounted) context.go('/welcome');
              } on AppException catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(e.message)),
                  );
                }
              }
            },
            child: const Text(
              'Delete Account',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<UserProfile?>>(currentProfileProvider,
        (previous, next) {
      next.whenData((profile) {
        if (profile != null && _nameController.text.isEmpty) {
          _nameController.text = profile.name;
        }
      });
    });

    final profileAsync = ref.watch(currentProfileProvider);

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('Account Details', style: AppTypography.sectionHeading),
      ),
      body: profileAsync.when(
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(message: 'Unable to load profile.'),
        data: (profile) => SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Avatar (Entire avatar area and text are clickable)
                GestureDetector(
                  onTap: _isUploadingImage ? null : _pickImage,
                  behavior: HitTestBehavior.opaque,
                  child: MouseRegion(
                    cursor: _isUploadingImage
                        ? SystemMouseCursors.basic
                        : SystemMouseCursors.click,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Stack(
                          alignment: Alignment.bottomRight,
                          children: [
                            _isUploadingImage
                                ? Container(
                                    width: 88,
                                    height: 88,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: AppColors.primaryCoral
                                          .withValues(alpha: 0.1),
                                    ),
                                    child: const Center(
                                      child: SizedBox(
                                        width: 32,
                                        height: 32,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 3,
                                          color: AppColors.primaryCoral,
                                        ),
                                      ),
                                    ),
                                  )
                                : ElliMateAvatar(
                                    imageUrl: profile?.avatarUrl,
                                    name: profile?.name ?? '?',
                                    radius: 44,
                                  ),
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: AppColors.primaryCoral,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: AppColors.creamBackground,
                                  width: 2.5,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.15),
                                    blurRadius: 4,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: const Icon(
                                Icons.camera_alt_rounded,
                                size: 16,
                                color: AppColors.white,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_isUploadingImage) ...[
                              const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.primaryCoral,
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Text(
                              _isUploadingImage
                                  ? 'Uploading photo...'
                                  : 'Change photo',
                              style: AppTypography.small.copyWith(
                                color: AppColors.primaryCoral,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 28),

                ElliMateTextField(
                  label: 'Name',
                  controller: _nameController,
                  textCapitalization: TextCapitalization.words,
                  prefixIcon: Icons.person_outline_rounded,
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) {
                      return 'Name is required';
                    }
                    if (v.trim().length < 2) return 'At least 2 characters';
                    return null;
                  },
                ),
                const SizedBox(height: 16),

                // Email (read-only)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Email', style: AppTypography.labelText),
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 14),
                      decoration: BoxDecoration(
                        color: AppColors.lightBorder.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Text(
                        profile?.email ?? '',
                        style: AppTypography.body
                            .copyWith(color: AppColors.secondaryText),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _VisibilityDropdown(
                  label: 'Who can see your email',
                  value: _emailVisibility,
                  onChanged: (v) => setState(() => _emailVisibility = v),
                ),
                const SizedBox(height: 16),

                ElliMateTextField(
                  label: 'Phone (optional)',
                  hint: 'e.g. +234 801 234 5678',
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  prefixIcon: Icons.phone_outlined,
                  validator: (v) {
                    final t = (v ?? '').trim();
                    if (t.isEmpty) return null;
                    if (!RegExp(r'^[0-9+() .-]{5,25}$').hasMatch(t)) {
                      return 'Enter a valid phone number';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 10),
                _VisibilityDropdown(
                  label: 'Who can see your phone',
                  value: _phoneVisibility,
                  onChanged: (v) => setState(() => _phoneVisibility = v),
                ),
                const SizedBox(height: 16),

                ElliMateTextField(
                  label: 'About / Bio (optional)',
                  hint: 'A short note for your roommates',
                  controller: _bioController,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  prefixIcon: Icons.notes_rounded,
                  validator: (v) {
                    if ((v ?? '').trim().length > 300) {
                      return 'Bio must be 300 characters or less';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 10),
                _VisibilityDropdown(
                  label: 'Who can see your bio',
                  value: _bioVisibility,
                  onChanged: (v) => setState(() => _bioVisibility = v),
                ),

                if (_errorMessage != null) ...[
                  const SizedBox(height: 16),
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

                const SizedBox(height: 32),
                ElliMateButton(
                  label: 'Save Changes',
                  onPressed: _saveProfile,
                  isLoading: _isLoading,
                ),

                const SizedBox(height: 40),
                const Divider(color: AppColors.lightBorder),
                const SizedBox(height: 16),

                Text(
                  'Danger Zone',
                  style: AppTypography.small.copyWith(
                    color: AppColors.error,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: OutlinedButton(
                    onPressed: _confirmDeleteAccount,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.error,
                      side: const BorderSide(color: AppColors.error),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: Text('Delete Account',
                        style: AppTypography.bodySemiBold
                            .copyWith(color: AppColors.error)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VisibilityDropdown extends StatelessWidget {
  const _VisibilityDropdown({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Icon(Icons.visibility_outlined,
            size: 16, color: AppColors.secondaryText),
        const SizedBox(width: 8),
        Expanded(
          child: Text(label, style: AppTypography.caption),
        ),
        DropdownButton<String>(
          value: value,
          underline: const SizedBox.shrink(),
          style: AppTypography.caption.copyWith(
            color: AppColors.primaryNavy,
            fontWeight: FontWeight.w600,
          ),
          items: const [
            DropdownMenuItem(value: 'members', child: Text('Roommates')),
            DropdownMenuItem(value: 'admins', child: Text('Admins only')),
            DropdownMenuItem(value: 'private', child: Text('Only me')),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ],
    );
  }
}
