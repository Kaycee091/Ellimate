import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../shared/widgets/back_navigation.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../data/support_repository.dart';

/// The signed-in user's own support requests, newest first.
final mySupportRequestsProvider =
    FutureProvider.autoDispose<List<SupportRequestSummary>>((ref) {
  return ref.watch(supportRepositoryProvider).myRequests();
});

/// Write to ElliMate support from inside the app. Requests reach the
/// platform team's dashboard; replies come by email.
class SupportRequestScreen extends ConsumerStatefulWidget {
  const SupportRequestScreen({super.key});

  @override
  ConsumerState<SupportRequestScreen> createState() =>
      _SupportRequestScreenState();
}

class _SupportRequestScreenState extends ConsumerState<SupportRequestScreen> {
  final _formKey = GlobalKey<FormState>();
  final _subject = TextEditingController();
  final _message = TextEditingController();
  SupportCategory _category = SupportCategory.problem;
  bool _sending = false;

  @override
  void dispose() {
    _subject.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending || !(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    setState(() => _sending = true);
    String? version;
    try {
      final info = await PackageInfo.fromPlatform();
      version = '${info.version}+${info.buildNumber}';
    } catch (_) {}
    try {
      await ref.read(supportRepositoryProvider).submit(
            category: _category,
            subject: _subject.text,
            message: _message.text,
            appVersion: version,
          );
      if (!mounted) return;
      _subject.clear();
      _message.clear();
      ref.invalidate(mySupportRequestsProvider);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text("Request sent. We'll reply to your account's email address."),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(friendlyError(e))));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final requests = ref.watch(mySupportRequestsProvider);
    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('Send a request', style: AppTypography.sectionHeading),
      ),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(mySupportRequestsProvider),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              'Tell the ElliMate team what you need. Only the ElliMate support '
              "team can read it, not your roommates. We'll reply by email.",
              style: AppTypography.body.copyWith(color: AppColors.secondaryText),
            ),
            const SizedBox(height: 20),
            Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('What is it about?', style: AppTypography.labelText),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final c in SupportCategory.values)
                        ChoiceChip(
                          key: ValueKey('support-category-${c.value}'),
                          label: Text(c.label),
                          selected: _category == c,
                          onSelected: _sending
                              ? null
                              : (_) => setState(() => _category = c),
                          selectedColor: AppColors.lightCoral,
                          labelStyle: AppTypography.small.copyWith(
                            color: _category == c
                                ? AppColors.primaryNavy
                                : AppColors.secondaryText,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  TextFormField(
                    key: const ValueKey('support-subject'),
                    controller: _subject,
                    enabled: !_sending,
                    maxLength: supportSubjectMax,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Subject',
                      hintText: 'For example: Laundry booking does not save',
                    ),
                    validator: (v) {
                      final t = (v ?? '').trim();
                      if (t.length < supportSubjectMin) {
                        return 'Please write a short subject.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    key: const ValueKey('support-message'),
                    controller: _message,
                    enabled: !_sending,
                    minLines: 5,
                    maxLines: 10,
                    maxLength: supportMessageMax,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Message',
                      hintText: 'What happened, and what did you expect?',
                      alignLabelWithHint: true,
                    ),
                    validator: (v) {
                      final t = (v ?? '').trim();
                      if (t.length < supportMessageMin) {
                        return 'Please describe it in at least $supportMessageMin characters.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 4),
                  Text(
                    "Don't include passwords or codes. Your app version is "
                    'sent with the request to help us find problems.',
                    style: AppTypography.caption
                        .copyWith(color: AppColors.secondaryText),
                  ),
                  const SizedBox(height: 16),
                  ElliMateButton(
                    key: const ValueKey('support-send'),
                    label: 'Send request',
                    icon: Icons.send_rounded,
                    isLoading: _sending,
                    onPressed: _sending ? null : _send,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 32),
            Text('Your requests', style: AppTypography.sectionHeading),
            const SizedBox(height: 12),
            requests.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => Text(
                friendlyError(e),
                style: AppTypography.small.copyWith(color: AppColors.error),
              ),
              data: (list) => list.isEmpty
                  ? Text(
                      'No requests yet. You can also email '
                      '${AppConstants.supportEmail}.',
                      style: AppTypography.small
                          .copyWith(color: AppColors.secondaryText),
                    )
                  : Column(
                      children: [for (final r in list) _RequestTile(r)],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RequestTile extends StatelessWidget {
  const _RequestTile(this.request);
  final SupportRequestSummary request;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (request.status) {
      'closed' => (AppColors.success.withValues(alpha: 0.12), AppColors.success),
      'in_progress' => (AppColors.blue.withValues(alpha: 0.10), AppColors.blue),
      _ => (AppColors.lightCoral, AppColors.primaryCoral),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.lightBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(request.subject,
                    style: AppTypography.bodyMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(request.statusLabel,
                    style: AppTypography.caption
                        .copyWith(color: fg, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${request.category.label} · '
            '${DateFormat('d MMM yyyy, HH:mm').format(request.createdAt)}',
            style: AppTypography.caption.copyWith(color: AppColors.secondaryText),
          ),
          const SizedBox(height: 6),
          Text(request.message,
              style: AppTypography.small,
              maxLines: 3,
              overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}
