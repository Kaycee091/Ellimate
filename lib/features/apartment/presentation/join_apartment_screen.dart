import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/pending_invite.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../../../shared/widgets/ellimate_text_field.dart';
import '../data/apartment_repository.dart';
import '../domain/apartment_entry.dart';

/// Join an apartment with an invitation code (typed, pasted, or from an
/// invitation link). The apartment is shown first and the user must
/// confirm: nobody is ever added automatically.
class JoinApartmentScreen extends ConsumerStatefulWidget {
  const JoinApartmentScreen({super.key, this.initialCode});

  final String? initialCode;

  @override
  ConsumerState<JoinApartmentScreen> createState() =>
      _JoinApartmentScreenState();
}

class _JoinApartmentScreenState extends ConsumerState<JoinApartmentScreen> {
  final _formKey = GlobalKey<FormState>();
  final _codeController = TextEditingController();
  bool _isLoading = false;
  bool _joined = false; // stays on until Home opens: no second join
  bool _fromLink = false;
  String? _errorMessage;
  InvitePreview? _preview;
  String? _previewCode;

  @override
  void initState() {
    super.initState();
    final code = widget.initialCode ?? PendingInvite.code;
    if (code != null && code.isNotEmpty) {
      _codeController.text = PendingInvite.normalize(code);
      _fromLink = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkCode());
    }
  }

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  String get _code => PendingInvite.normalize(_codeController.text);

  Future<void> _checkCode() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_isLoading) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _preview = null;
    });
    try {
      final preview =
          await ref.read(apartmentRepositoryProvider).previewInvite(_code);
      setState(() {
        _preview = preview;
        _previewCode = _code;
      });
    } on InvitePreviewUnavailable {
      // Database without migration 009: no preview, confirm by name-less step
      setState(() => _previewCode = _code);
    } on AppException catch (e) {
      setState(() => _errorMessage = e.message);
      if (_fromLink) await PendingInvite.clear();
    } catch (_) {
      setState(() => _errorMessage = 'Unable to check this invitation.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _confirmJoin() async {
    if (_isLoading || _joined || _previewCode == null) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final user = ref.read(currentUserProvider);
      if (user == null) {
        throw const AppAuthException(message: 'Not authenticated.');
      }
      try {
        await ref.read(apartmentRepositoryProvider).joinApartment(
              inviteCode: _previewCode!,
              userId: user.id,
            );
      } on ConflictException catch (e) {
        // A retry after a join whose response was lost: already in.
        if (e.code != alreadyMemberCode) rethrow;
      }
      await PendingInvite.clear();
      // Membership confirmed by the server: load the new apartment before
      // opening Home, so it never shows the state from before the join.
      await enterNewApartmentWith(ref);
      if (!mounted) return;
      _joined = true;
      context.go('/home');
    } on AppException catch (e) {
      if (mounted) setState(() => _errorMessage = e.message);
    } catch (e) {
      if (mounted) {
        setState(() =>
            _errorMessage = 'Unable to join apartment. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Already a member (e.g. joined on another phone): load it, then Home.
  Future<void> _openApartment() async {
    if (_isLoading || _joined) return;
    setState(() => _isLoading = true);
    await PendingInvite.clear();
    await enterNewApartmentWith(ref);
    if (!mounted) return;
    _joined = true;
    context.go('/home');
  }

  Future<void> _notNow() async {
    await PendingInvite.clear();
    if (!mounted) return;
    final inApartment = ref.read(currentMembershipProvider).valueOrNull != null;
    context.go(inApartment ? '/home' : '/apartment/setup');
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          onPressed: _notNow,
        ),
        title: Text('Join Apartment', style: AppTypography.sectionHeading),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                height: 150,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      AppColors.blue.withValues(alpha: 0.9),
                      AppColors.purple.withValues(alpha: 0.9)
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.people_alt_rounded,
                        size: 48, color: AppColors.white),
                    const SizedBox(height: 8),
                    Text(
                      _fromLink
                          ? 'You were invited to an apartment'
                          : 'Join an existing apartment',
                      style: const TextStyle(
                        color: AppColors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'Enter or paste the invitation code (or the whole invitation '
                'message) you received from a roommate.',
                style:
                    AppTypography.body.copyWith(color: AppColors.secondaryText),
              ),
              const SizedBox(height: 20),
              ElliMateTextField(
                label: 'Invitation code',
                hint: 'e.g. K7QW2M9P',
                controller: _codeController,
                textCapitalization: TextCapitalization.characters,
                prefixIcon: Icons.vpn_key_rounded,
                textInputAction: TextInputAction.done,
                onChanged: (_) {
                  if (_preview != null || _previewCode != null) {
                    setState(() {
                      _preview = null;
                      _previewCode = null;
                    });
                  }
                },
                onSubmitted: (_) => _checkCode(),
                validator: (v) {
                  final code = PendingInvite.normalize(v ?? '');
                  if (code.isEmpty) return 'Invitation code is required';
                  if (code.length < 4) return 'Enter a valid invitation code';
                  return null;
                },
              ),
              if (_errorMessage != null) ...[
                const SizedBox(height: 16),
                _ErrorBox(message: _errorMessage!),
              ],
              const SizedBox(height: 24),
              if (_previewCode == null)
                ElliMateButton(
                  label: 'Check invitation',
                  onPressed: _checkCode,
                  isLoading: _isLoading,
                )
              else ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppColors.cardSurface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.lightBorder),
                    boxShadow: AppColors.cardShadow,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Apartment', style: AppTypography.caption),
                      const SizedBox(height: 2),
                      Text(preview?.apartmentName ?? 'Invitation found',
                          style: AppTypography.sectionHeading),
                      if (preview != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          '${preview.memberCount} ${preview.memberCount == 1 ? 'member' : 'members'}',
                          style: AppTypography.small,
                        ),
                      ],
                      if (preview?.alreadyMember == true) ...[
                        const SizedBox(height: 10),
                        Text('You are already a member of this apartment.',
                            style: AppTypography.small
                                .copyWith(color: AppColors.success)),
                      ] else if (preview?.inOtherApartment == true) ...[
                        const SizedBox(height: 10),
                        Text(
                          'You already belong to another apartment. Leave it '
                          'first (Profile → Apartment settings) to join this one.',
                          style: AppTypography.small
                              .copyWith(color: AppColors.error),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                if (preview?.alreadyMember == true)
                  ElliMateButton(
                    label: 'Open apartment',
                    onPressed: _openApartment,
                    isLoading: _isLoading,
                  )
                else
                  ElliMateButton(
                    label: 'Confirm and join',
                    onPressed:
                        preview?.inOtherApartment == true ? null : _confirmJoin,
                    isLoading: _isLoading,
                  ),
                const SizedBox(height: 8),
                Center(
                  child: TextButton(
                    onPressed: _notNow,
                    child: const Text('Not now'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.error.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: AppColors.error, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: AppTypography.small.copyWith(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
  }
}
