import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../shared/widgets/ellimate_button.dart';

class VerifyOtpScreen extends ConsumerStatefulWidget {
  const VerifyOtpScreen({
    super.key,
    required this.email,
  });

  final String email;

  @override
  ConsumerState<VerifyOtpScreen> createState() => _VerifyOtpScreenState();
}

class _VerifyOtpScreenState extends ConsumerState<VerifyOtpScreen> {
  final _otpController = TextEditingController();
  final _focusNode = FocusNode();

  bool _isLoading = false;
  bool _isResending = false;
  String? _errorMessage;
  String? _successMessage;

  // 60-second cooldown timer for resending OTP
  int _resendCooldown = 60;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _startCooldownTimer();
    _otpController.addListener(_onOtpChanged);

    // Auto-focus the OTP input after build
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  void _onOtpChanged() {
    setState(() {
      _errorMessage = null;
      _successMessage = null;
    });

    // Auto-submit when all 6 digits are entered
    if (_otpController.text.length == 6 && !_isLoading) {
      _verifyOtp();
    }
  }

  void _startCooldownTimer() {
    _timer?.cancel();
    setState(() => _resendCooldown = 60);
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_resendCooldown > 0) {
        setState(() => _resendCooldown--);
      } else {
        timer.cancel();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _otpController.removeListener(_onOtpChanged);
    _otpController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _verifyOtp() async {
    final otp = _otpController.text.trim();
    if (otp.length != 6) {
      setState(
          () => _errorMessage = 'Please enter the 6-digit verification code.');
      return;
    }
    if (_isLoading) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _successMessage = null;
    });

    try {
      await ref.read(authRepositoryProvider).verifyEmailOtp(
            email: widget.email.trim(),
            token: otp,
          );

      if (!mounted) return;

      // Check apartment membership to navigate to the correct destination
      final user = ref.read(authRepositoryProvider).currentUser;
      if (user != null) {
        String destination = '/apartment/setup';
        try {
          final membership = await ref
              .read(apartmentRepositoryProvider)
              .fetchCurrentMembership(user.id);
          if (membership != null) destination = '/home';
        } catch (_) {
          // New accounts have no apartment yet; setup is the right default.
        }

        if (!mounted) return;
        context.go(destination);
      } else {
        // Fallback to login if session was not established
        context.go('/login');
      }
    } on AppException catch (e) {
      setState(() => _errorMessage = e.message);
    } catch (e) {
      setState(() => _errorMessage =
          'Unable to verify code. Please check your internet connection.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _resendOtp() async {
    if (_resendCooldown > 0 || _isResending) return;

    setState(() {
      _isResending = true;
      _errorMessage = null;
      _successMessage = null;
    });

    try {
      await ref.read(authRepositoryProvider).resendEmailOtp(
            email: widget.email.trim(),
          );

      if (!mounted) return;

      _otpController.clear();
      _startCooldownTimer();
      setState(() {
        _successMessage = 'A new 6-digit verification code has been sent.';
      });
      _focusNode.requestFocus();
    } on AppException catch (e) {
      setState(() => _errorMessage = e.message);
    } catch (e) {
      setState(
          () => _errorMessage = 'Unable to resend code. Please try again.');
    } finally {
      if (mounted) setState(() => _isResending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final emailDisplay = widget.email.trim().isNotEmpty
        ? widget.email.trim()
        : 'your registered email';

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      body: Column(
        children: [
          // Header with brand gradient
          Container(
            height: 200,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: AppColors.brandGradient,
              ),
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(32),
                bottomRight: Radius.circular(32),
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          icon: const Icon(
                            Icons.arrow_back_ios_rounded,
                            color: AppColors.white,
                            size: 20,
                          ),
                          onPressed: () {
                            if (context.canPop()) {
                              context.pop();
                            } else {
                              context.go('/register');
                            }
                          },
                        ),
                        const SizedBox(width: 12),
                        Text(
                          'ElliMate',
                          style: AppTypography.sectionHeading.copyWith(
                            color: AppColors.white,
                            fontSize: 20,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'Verify your\nemail',
                      style: AppTypography.largeHeading.copyWith(
                        color: AppColors.white,
                        fontSize: 30,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Enter the 6-digit verification code sent to you.',
                      style: AppTypography.small.copyWith(
                        color: AppColors.white.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Main form body
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const SizedBox(height: 8),

                  // Mail icon badge
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: AppColors.lightCoral,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Icon(
                      Icons.mark_email_unread_outlined,
                      color: AppColors.primaryCoral,
                      size: 32,
                    ),
                  ),
                  const SizedBox(height: 16),

                  Text(
                    'Code sent to',
                    style: AppTypography.small.copyWith(
                      color: AppColors.secondaryText,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    emailDisplay,
                    style: AppTypography.bodyMedium.copyWith(
                      color: AppColors.primaryNavy,
                      fontWeight: FontWeight.w600,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 28),

                  // 6-digit OTP Box Visualizer with hidden underlying TextField
                  GestureDetector(
                    onTap: () => _focusNode.requestFocus(),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // Visible 6 PIN Cells
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: List.generate(6, (index) {
                            final text = _otpController.text;
                            final isFilled = index < text.length;
                            final isCurrent =
                                index == text.length && _focusNode.hasFocus;
                            final char = isFilled ? text[index] : '';

                            return Container(
                              width: 44,
                              height: 54,
                              margin: const EdgeInsets.symmetric(horizontal: 4),
                              decoration: BoxDecoration(
                                color: AppColors.cardSurface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isCurrent
                                      ? AppColors.primaryCoral
                                      : isFilled
                                          ? AppColors.primaryNavy
                                          : AppColors.lightBorder,
                                  width: isCurrent || isFilled ? 2 : 1,
                                ),
                                boxShadow: isCurrent
                                    ? [
                                        BoxStyles.glow(
                                          AppColors.primaryCoral
                                              .withValues(alpha: 0.25),
                                        ),
                                      ]
                                    : null,
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                char,
                                style: AppTypography.largeHeading.copyWith(
                                  fontSize: 24,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.primaryNavy,
                                ),
                              ),
                            );
                          }),
                        ),

                        // Invisible overlay TextField for input handling and keyboard support
                        Opacity(
                          opacity: 0,
                          child: TextField(
                            controller: _otpController,
                            focusNode: _focusNode,
                            keyboardType: TextInputType.number,
                            textInputAction: TextInputAction.done,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(6),
                            ],
                            onSubmitted: (_) => _verifyOtp(),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Success message banner
                  if (_successMessage != null) ...[
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.success.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.success.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.check_circle_outline,
                            color: AppColors.success,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _successMessage!,
                              style: AppTypography.small.copyWith(
                                color: AppColors.success,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Error message banner
                  if (_errorMessage != null) ...[
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.error.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.error.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline,
                            color: AppColors.error,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _errorMessage!,
                              style: AppTypography.small.copyWith(
                                color: AppColors.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 28),

                  // Verify Button
                  ElliMateButton(
                    label: 'Verify Code',
                    icon: Icons.check_circle_rounded,
                    onPressed:
                        _otpController.text.length == 6 ? _verifyOtp : null,
                    isLoading: _isLoading,
                  ),

                  const SizedBox(height: 20),

                  // Resend OTP Row with countdown
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        "Didn't receive the code? ",
                        style: AppTypography.small,
                      ),
                      if (_isResending)
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else if (_resendCooldown > 0)
                        Text(
                          'Resend in ${_resendCooldown}s',
                          style: AppTypography.smallMedium.copyWith(
                            color: AppColors.secondaryText,
                          ),
                        )
                      else
                        GestureDetector(
                          onTap: _resendOtp,
                          child: Text(
                            'Resend Code',
                            style: AppTypography.smallMedium.copyWith(
                              color: AppColors.primaryCoral,
                              fontWeight: FontWeight.bold,
                              decoration: TextDecoration.underline,
                              decorationColor: AppColors.primaryCoral,
                            ),
                          ),
                        ),
                    ],
                  ),

                  const SizedBox(height: 28),

                  // Helpful hints & Back options
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.lightCoral.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.info_outline,
                          color: AppColors.primaryCoral,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Check your spam or junk folder if you do not see the email in your inbox within a few moments.',
                            style: AppTypography.caption.copyWith(
                              color: AppColors.primaryNavy,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 20),

                  // Back to sign up / Change email
                  GestureDetector(
                    onTap: () => context.go('/register'),
                    child: Text(
                      'Wrong email? Return to sign up',
                      style: AppTypography.smallMedium.copyWith(
                        color: AppColors.secondaryText,
                        decoration: TextDecoration.underline,
                        decorationColor: AppColors.secondaryText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// Helper class for box shadows
class BoxStyles {
  static BoxShadow glow(Color color) {
    return BoxShadow(
      color: color,
      blurRadius: 8,
      spreadRadius: 1,
    );
  }
}
