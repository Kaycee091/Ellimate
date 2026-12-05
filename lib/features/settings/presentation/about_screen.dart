import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/constants/app_constants.dart';

/// Public information about the app (no internal technical details).
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  Future<void> _email(BuildContext context) async {
    final uri = Uri(
      scheme: 'mailto',
      path: AppConstants.supportEmail,
      query:
          'subject=${Uri.encodeComponent('${AppConstants.appName} support request')}',
    );
    var ok = false;
    try {
      ok = await launchUrl(uri);
    } catch (_) {}
    if (!ok) {
      await Clipboard.setData(
          const ClipboardData(text: AppConstants.supportEmail));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content:
              Text('No email app found — ${AppConstants.supportEmail} copied.'),
        ));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('About', style: AppTypography.sectionHeading),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            const SizedBox(height: 20),
            Container(
              width: 100,
              height: 100,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: AppColors.brandGradient,
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(24),
              ),
              child: const Icon(Icons.home_rounded,
                  size: 52, color: AppColors.white),
            ),
            const SizedBox(height: 16),
            Text(AppConstants.appName,
                style: AppTypography.largeHeading.copyWith(fontSize: 30)),
            const SizedBox(height: 4),
            Text(
              AppConstants.appTagline,
              style:
                  AppTypography.body.copyWith(color: AppColors.secondaryText),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FutureBuilder<PackageInfo>(
              future: PackageInfo.fromPlatform(),
              builder: (context, snap) {
                final v = snap.data;
                final version = v == null || v.version.isEmpty
                    ? AppConstants.appVersion
                    : v.version;
                return Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.lightCoral,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    'Version $version',
                    style: AppTypography.small.copyWith(
                      color: AppColors.primaryCoral,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 28),
            Text(
              '${AppConstants.appName} helps roommates share an apartment: '
              'chat, chores, laundry, shared expenses, polls and updates in '
              'one place.',
              style: AppTypography.body
                  .copyWith(color: AppColors.secondaryText, height: 1.5),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 28),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.cardSurface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.lightBorder),
              ),
              child: Column(
                children: [
                  const _AboutRow(
                      label: 'Available for', value: 'Android and iOS'),
                  const Divider(height: 20, color: AppColors.lightBorder),
                  InkWell(
                    onTap: () => _email(context),
                    child: const _AboutRow(
                      label: 'Support',
                      value: AppConstants.supportEmail,
                      link: true,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 32),
            Text(
              '© ${DateTime.now().year} ${AppConstants.appName}. All rights reserved.',
              style: AppTypography.caption,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _AboutRow extends StatelessWidget {
  const _AboutRow(
      {required this.label, required this.value, this.link = false});
  final String label;
  final String value;
  final bool link;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(label,
            style: AppTypography.body.copyWith(color: AppColors.secondaryText)),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: AppTypography.bodyMedium.copyWith(
              color: link ? AppColors.blue : null,
              decoration: link ? TextDecoration.underline : null,
            ),
          ),
        ),
      ],
    );
  }
}
