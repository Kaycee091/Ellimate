import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../chat/presentation/chat_screen.dart'
    show readReceiptsSettingProvider;

/// Privacy controls (read receipts, app lock) and the privacy policy.
class PrivacyScreen extends ConsumerStatefulWidget {
  const PrivacyScreen({super.key});

  @override
  ConsumerState<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends ConsumerState<PrivacyScreen> {
  bool? _receipts; // optimistic value while saving
  bool _saving = false;

  Future<void> _setReceipts(bool value) async {
    setState(() {
      _receipts = value;
      _saving = true;
    });
    try {
      await ref.read(chatRepositoryProvider).setReadReceipts(value);
      ref.invalidate(readReceiptsSettingProvider);
    } on AppException catch (e) {
      if (mounted) {
        setState(() => _receipts = !value);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final setting = ref.watch(readReceiptsSettingProvider);
    final receipts = _receipts ?? setting.valueOrNull ?? true;

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('Privacy & security', style: AppTypography.sectionHeading),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              decoration: BoxDecoration(
                color: AppColors.cardSurface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.lightBorder),
              ),
              child: Column(
                children: [
                  SwitchListTile(
                    key: const ValueKey('read-receipts-switch'),
                    secondary: const Icon(Icons.done_all_rounded,
                        color: AppColors.primaryNavy),
                    title: Text('Read receipts',
                        style: AppTypography.bodySemiBold),
                    subtitle: Text(
                      receipts
                          ? 'Roommates can see when you have read their messages.'
                          : 'Roommates cannot see when you read messages. You still see delivery ticks.',
                      style: AppTypography.small,
                    ),
                    value: receipts,
                    onChanged:
                        _saving || setting.isLoading ? null : _setReceipts,
                  ),
                  const Divider(height: 1, color: AppColors.lightBorder),
                  ListTile(
                    leading: const Icon(Icons.lock_outline_rounded,
                        color: AppColors.primaryNavy),
                    title: Text('App lock', style: AppTypography.bodySemiBold),
                    subtitle: Text(
                      'Protect ${AppConstants.appName} with a PIN, fingerprint or face.',
                      style: AppTypography.small,
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/settings/app-lock'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),
            Text('Privacy Policy', style: AppTypography.screenHeading),
            const SizedBox(height: 8),
            Text('Last updated: December 2026', style: AppTypography.small),
            const SizedBox(height: 20),
            const _PrivacySection(
              title: 'Data We Collect',
              content:
                  'ElliMate collects only what the app needs to work: your name, email address and optional profile photo, and the apartment information you and your roommates add (chat messages and files, chores, laundry bookings, expenses, polls and updates).',
            ),
            const _PrivacySection(
              title: 'How We Use Your Data',
              content:
                  'Your data is used only to run ElliMate for you and your roommates. We do not sell your data or use it for advertising.',
            ),
            const _PrivacySection(
              title: 'Who Can See What',
              content:
                  'Only members of your apartment see its content, and new members do not see what was shared before they joined. Chat files are private and opened through short-lived links. Turning read receipts off hides when you read messages.',
            ),
            const _PrivacySection(
              title: 'Data Storage and Security',
              content:
                  'Your data is stored in a secure cloud database where access rules are enforced on the server for every request. Push notifications contain only short summaries. The app lock PIN never leaves your device: only a salted hash is kept in the device\'s secure storage, and fingerprints or face data are handled by your phone, never by ElliMate.',
            ),
            const _PrivacySection(
              title: 'Your Rights',
              content:
                  'You can update your details or delete your account at any time from Account settings. Deleting your account permanently removes your personal data.',
            ),
            _PrivacySection(
              title: 'Contact',
              content:
                  'For privacy questions, email ${AppConstants.supportEmail}.',
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacySection extends StatelessWidget {
  const _PrivacySection({required this.title, required this.content});
  final String title;
  final String content;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: AppTypography.sectionHeading.copyWith(fontSize: 16)),
          const SizedBox(height: 6),
          Text(content,
              style: AppTypography.body
                  .copyWith(color: AppColors.secondaryText, height: 1.6)),
        ],
      ),
    );
  }
}
