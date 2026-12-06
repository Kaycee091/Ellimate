import 'package:flutter/material.dart';
import '../../../shared/widgets/back_navigation.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/constants/app_constants.dart';

class HelpSupportScreen extends StatelessWidget {
  const HelpSupportScreen({super.key});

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
        title: Text('Help & Support', style: AppTypography.sectionHeading),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Hero
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: AppColors.brandGradient,
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                children: [
                  const Icon(Icons.support_agent_rounded,
                      size: 48, color: AppColors.white),
                  const SizedBox(height: 8),
                  Text(
                    'How can we help?',
                    style: AppTypography.sectionHeading
                        .copyWith(color: AppColors.white),
                  ),
                  Text(
                    "We're here to make apartment life easier.",
                    style: AppTypography.small.copyWith(
                        color: AppColors.white.withValues(alpha: 0.85)),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),

            Text('Frequently Asked Questions',
                style: AppTypography.sectionHeading),
            const SizedBox(height: 12),

            _FaqCard(
              question: "How do I invite roommates to my apartment?",
              answer:
                  "Admins (and members, if an admin allows it) open Profile → Apartment settings and tap the share button on the invitation card. This sends a short message with the invitation code (and a link once ElliMate has its website); the Copy button copies just the code. Admins can also generate a new code or revoke the current one at any time; old codes stop working immediately.",
            ),
            _FaqCard(
              question: "How do I join an apartment using an invitation link?",
              answer:
                  "Ask a member of the apartment to share the invitation with you. If ElliMate is already installed on your phone, tapping the link opens the app on the \"Join apartment\" screen with the code filled in; if you are not signed in yet, sign in or register first and the app brings you back to it. Check the apartment name and tap \"Confirm and join\" — nobody is ever added without confirming. If the link does not open the app (for example because ElliMate was not installed yet, or the messaging app does not make the link tappable), install ElliMate, sign in, choose \"Join apartment\" and type or paste the invitation code from the message. Admins can revoke or regenerate codes, so ask for a new invitation if a code no longer works.",
            ),
            _FaqCard(
              question: "How does laundry booking work?",
              answer:
                  "Go to the Laundry screen and tap \"Book laundry\". Select a date and an available time slot. Only one person can book each slot, so conflicts are prevented automatically. To free a slot, tap the ✕ on your booking. You get a reminder shortly before your slot starts.",
            ),
            _FaqCard(
              question: "Can I change my apartment?",
              answer:
                  "You can belong to one apartment at a time. To switch, go to Profile → Apartment settings → Leave apartment, then create a new apartment or join one with an invitation. If you are the main admin, the role passes to another admin (or the longest-standing member) when you leave.",
            ),
            _FaqCard(
              question: "What can admins and the main admin do?",
              answer:
                  "The main admin (usually the person who created the apartment) can make other members admins, remove the admin role, and hand over the main admin role. Admins manage invitations, chores, expenses, polls and updates, and can remove regular members. Only the main admin can remove other admins, and nobody else can remove the main admin or delete their messages.",
            ),
            _FaqCard(
              question: "How do I post apartment updates?",
              answer:
                  "Admins can post updates from the Updates screen with \"+ New Update\".",
            ),
            _FaqCard(
              question: "How do chores work?",
              answer:
                  "Open Chores from the Home screen. Admins add chores, assign them to one or more roommates (or everyone), pick a category, set a due date and time and choose how often they repeat. Chores assigned to you appear at the top of your Home screen; tap \"Done\" when finished. Repeating chores schedule the next one automatically, and the History tab shows who completed what.",
            ),
            _FaqCard(
              question: "How do shared expenses work?",
              answer:
                  "Open Expenses from the Home screen. Admins add a bill (amount, currency, category, due date and receipt) and split it equally, by amounts or by percentages. Every member can see the totals, who has paid and who still owes; totals in different currencies are always kept separate. Pay your share the usual way (ElliMate does not move money), then open the expense and tap \"Confirm a payment\". It counts as paid once an admin verifies it.",
            ),
            _FaqCard(
              question: "How do polls work?",
              answer:
                  "Admins create polls from the Polls section at the bottom of Home (See all → New poll): a question, 2 to 10 options, a category, and optional closing date and time. They choose whether voting is anonymous, whether members may change their vote, and when results become visible. Everyone gets a notification when a poll opens and closes; polls close automatically at their closing time.",
            ),
            _FaqCard(
              question: "Can I delete a chat message or a file?",
              answer:
                  "Long-press a message. \"Delete for me\" removes it only from your chat. \"Delete for everyone\" removes it for the whole apartment: you can do this for your own messages, and admins can do it for other members’ messages (except the main admin’s). You can also remove only the attachment and keep the text. Your own messages can be edited; they are then marked \"Edited\".",
            ),
            _FaqCard(
              question: "What do the ticks next to my messages mean?",
              answer:
                  "One tick: sent. Two grey ticks: delivered to every roommate’s phone. Two blue ticks: read by every roommate. Long-press your message and choose \"Message info\" to see who has read it. Anyone can turn off read receipts in Profile → Privacy & security; their reading is then never shown.",
            ),
            _FaqCard(
              question: "What can I send in the chat?",
              answer:
                  "Text, photos, videos, voice notes and audio, and documents or any other file up to 25 MB. Tap the paperclip to attach. Files are private to your apartment. Tap a file to open it with an app on your phone (PDF reader, player, …) or long-press for \"Share or save\". The app asks before opening programs such as .apk or .exe files.",
            ),
            _FaqCard(
              question: "How do I lock ElliMate with a PIN or fingerprint?",
              answer:
                  "Go to Profile → Privacy & security → App lock and create a 6-digit PIN. You can then turn on fingerprint or face unlock (your password is asked once). Forgot the PIN? Tap \"Forgot PIN?\" on the lock screen: you sign in again with your password or an email code, then set a new PIN.",
            ),
            _FaqCard(
              question: "How do I turn off notifications?",
              answer:
                  "Go to Profile → Notifications to turn all notifications off, or only some types (chat, chores, expenses, polls, roommates and more). Turning a type off stops phone alerts for it; it still appears in the Notifications page. If your phone blocks ElliMate’s notifications, open Profile → App permissions and allow them.",
            ),

            const SizedBox(height: 28),
            Text('Contact Us', style: AppTypography.sectionHeading),
            const SizedBox(height: 12),

            _ContactCard(
              key: const ValueKey('support-request-entry'),
              icon: Icons.chat_bubble_outline_rounded,
              title: 'Send a request in the app',
              subtitle: 'Track its status here; we reply by email',
              color: AppColors.primaryNavy,
              onTap: () => context.push('/settings/help/request'),
            ),
            const SizedBox(height: 10),
            _ContactCard(
              icon: Icons.email_outlined,
              title: 'Contact Support',
              subtitle: AppConstants.supportEmail,
              color: AppColors.blue,
              onTap: () => _email(context, 'ElliMate support request'),
            ),
            const SizedBox(height: 10),
            _ContactCard(
              icon: Icons.bug_report_outlined,
              title: 'Report a Problem',
              subtitle: 'Tell us what went wrong',
              color: AppColors.primaryCoral,
              onTap: () => _email(
                context,
                'ElliMate problem report',
                body:
                    'What happened:\n\nWhat I expected:\n\nSteps to reproduce:\n',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FaqCard extends StatefulWidget {
  const _FaqCard({required this.question, required this.answer});
  final String question;
  final String answer;

  @override
  State<_FaqCard> createState() => _FaqCardState();
}

class _FaqCardState extends State<_FaqCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.lightBorder),
      ),
      child: ExpansionTile(
        title: Text(widget.question, style: AppTypography.bodyMedium),
        trailing: Icon(
          _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
          color: AppColors.primaryCoral,
        ),
        onExpansionChanged: (v) => setState(() => _expanded = v),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.answer,
              style: AppTypography.body
                  .copyWith(color: AppColors.secondaryText, height: 1.6)),
        ],
      ),
    );
  }
}

class _ContactCard extends StatelessWidget {
  const _ContactCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });
  final VoidCallback onTap;
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.cardSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.lightBorder),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: AppTypography.bodyMedium),
                    Text(subtitle, style: AppTypography.small),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.arrow_forward_ios_rounded,
                  size: 14, color: AppColors.secondaryText),
            ],
          ),
        ),
      ),
    );
  }
}

const _supportEmail = AppConstants.supportEmail;

/// Opens the user's email app addressed to support; if there is no email
/// app, copies the address instead so the user can still reach us.
Future<void> _email(
  BuildContext context,
  String subject, {
  String body = '',
}) async {
  final uri = Uri(
    scheme: 'mailto',
    path: _supportEmail,
    query: 'subject=${Uri.encodeComponent(subject)}'
        '&body=${Uri.encodeComponent(body)}',
  );
  var opened = false;
  try {
    opened = await launchUrl(uri);
  } catch (_) {}
  if (!opened) {
    await Clipboard.setData(const ClipboardData(text: _supportEmail));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No email app found — $_supportEmail copied.'),
        ),
      );
    }
  }
}
