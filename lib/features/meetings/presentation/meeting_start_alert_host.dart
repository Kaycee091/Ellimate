import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/meeting_start_alert.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/services/providers.dart';
import '../../../shared/models/meeting.dart';

/// Shows "Meeting started" over whatever screen is open when a meeting the
/// user may join starts while the app is in use. The tone itself is the
/// "Meeting started" notification shown at the same time (so the phone's
/// silent mode, Do Not Disturb and notification settings decide whether it
/// is heard). Joining, opening or dismissing stops it.
class MeetingStartAlertHost extends ConsumerStatefulWidget {
  const MeetingStartAlertHost({
    super.key,
    required this.child,
    required this.navigatorKey,
    this.alerts,
    this.silenced,
    this.fetchMeeting,
    this.open,
    this.silence,
  });

  final Widget child;

  /// The app's root navigator (the alert is shown on it).
  final GlobalKey<NavigatorState> navigatorKey;

  // Seams for tests; default to the real services.
  final Stream<MeetingStartAlert>? alerts;
  final Stream<String>? silenced;
  final Future<Meeting?> Function(String meetingId)? fetchMeeting;
  final void Function(String route)? open;
  final Future<void> Function(MeetingStartAlert alert)? silence;

  @override
  ConsumerState<MeetingStartAlertHost> createState() =>
      _MeetingStartAlertHostState();
}

class _MeetingStartAlertHostState extends ConsumerState<MeetingStartAlertHost> {
  StreamSubscription<MeetingStartAlert>? _alertsSub;
  StreamSubscription<String>? _silencedSub;

  /// The meeting whose alert is on screen, if any.
  String? _showing;

  @override
  void initState() {
    super.initState();
    _alertsSub = (widget.alerts ?? NotificationService.meetingStarts)
        .listen(_show);
    _silencedSub = (widget.silenced ?? NotificationService.meetingSilenced)
        .listen((meetingId) {
      if (_showing == meetingId) _close();
    });
  }

  @override
  void dispose() {
    _alertsSub?.cancel();
    _silencedSub?.cancel();
    super.dispose();
  }

  Future<void> _silence(MeetingStartAlert a) async {
    final s = widget.silence;
    if (s != null) return s(a);
    final id = a.notificationId;
    if (id != null) NotificationService.markOpened(id);
    await NotificationService.silenceMeetingStart(a.meetingId,
        notificationIds: [if (id != null) id]);
  }

  void _close() {
    final nav = widget.navigatorKey.currentState;
    if (_showing != null && nav != null && nav.canPop()) nav.pop();
    _showing = null;
  }

  Future<void> _show(MeetingStartAlert a) async {
    final ctx = widget.navigatorKey.currentContext;
    if (ctx == null || !mounted) return;
    // A newer start replaces the alert that is showing.
    if (_showing != null) _close();
    _showing = a.meetingId;
    final join = await showDialog<bool>(
      context: ctx,
      barrierDismissible: true,
      builder: (_) => _MeetingStartDialog(alert: a),
    );
    // Closed because the user joined elsewhere, or a newer alert replaced it.
    if (_showing != a.meetingId) return;
    _showing = null;
    await _silence(a);
    if (join == true) await _join(a);
  }

  Future<void> _join(MeetingStartAlert a) async {
    // The server decides: row-level security returns the meeting only to
    // people who may still join it.
    Meeting? m;
    try {
      m = await (widget.fetchMeeting ??
          (id) => ref.read(meetingsRepositoryProvider).fetchMeeting(id))(
        a.meetingId,
      );
    } catch (_) {
      _snack('Could not open the meeting. Check your connection.');
      return;
    }
    final check = checkMeetingForJoin(m);
    if (check != MeetingOpenCheck.join) {
      _snack(meetingOpenMessage(check));
      return;
    }
    final open = widget.open ?? NotificationService.navigateTo;
    open('${a.route}/room');
  }

  void _snack(String text) {
    final ctx = widget.navigatorKey.currentContext;
    if (ctx == null) return;
    ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _MeetingStartDialog extends StatelessWidget {
  const _MeetingStartDialog({required this.alert});
  final MeetingStartAlert alert;

  @override
  Widget build(BuildContext context) {
    final title = alert.meetingTitle;
    return AlertDialog(
      icon: Icon(
        alert.isVideo ? Icons.videocam_rounded : Icons.call_rounded,
        color: AppColors.primaryCoral,
        size: 36,
      ),
      title: Text(alert.heading, textAlign: TextAlign.center),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null && title.isNotEmpty)
            Text(title,
                style: AppTypography.bodySemiBold, textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text(
            alert.isVideo ? 'Video meeting · live now' : 'Voice meeting · live now',
            style: AppTypography.small.copyWith(color: AppColors.secondaryText),
          ),
        ],
      ),
      actionsAlignment: MainAxisAlignment.spaceEvenly,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Dismiss'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: AppColors.success),
          onPressed: () => Navigator.of(context).pop(true),
          icon: const Icon(Icons.call_rounded),
          label: const Text('Join'),
        ),
      ],
    );
  }
}
