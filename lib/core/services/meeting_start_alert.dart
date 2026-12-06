import '../../shared/models/meeting.dart';

/// "A meeting you can join has started." The server sends this once per
/// start, only to the people who may join (migration 015 marks it with
/// data.event = 'meeting_started').
class MeetingStartAlert {
  const MeetingStartAlert({
    required this.meetingId,
    required this.heading,
    required this.body,
    this.notificationId,
    this.meetingTitle,
    this.kind,
  });

  final String meetingId;

  /// The notification's title, e.g. "Ada started the meeting".
  final String heading;
  final String body;
  final String? notificationId;
  final String? meetingTitle;
  final String? kind;

  bool get isVideo => kind == 'video';
  String get route => '/meetings/$meetingId';
}

const meetingStartedEvent = 'meeting_started';

/// The alert in a notification (database row or FCM data), or null when it
/// is any other notification.
MeetingStartAlert? meetingStartFrom({
  required String? type,
  required Map<String, dynamic>? data,
  required String title,
  required String body,
  String? notificationId,
}) {
  if (type != 'meeting' || data == null) return null;
  if (data['event'] != meetingStartedEvent) return null;
  final id = data['meeting_id'];
  if (id is! String || id.isEmpty) return null;
  return MeetingStartAlert(
    meetingId: id,
    heading: title,
    body: body,
    notificationId:
        (notificationId != null && notificationId.isNotEmpty) ? notificationId : null,
    meetingTitle: data['meeting_title'] as String?,
    kind: data['meeting_kind'] as String?,
  );
}

/// Rings at most once per meeting start on this phone, even when the same
/// alert arrives twice (Realtime and FCM, a reconnect, an app restart).
/// The server already sends one per start; this is the phone's own guard.
class MeetingRingGuard {
  MeetingRingGuard({this.capacity = 50});
  final int capacity;
  final List<String> _rung = [];
  final Map<String, Set<String>> _notifications = {};

  /// True the first time for [meetingId]; false afterwards.
  bool claim(String meetingId) {
    if (_rung.contains(meetingId)) return false;
    _rung.add(meetingId);
    if (_rung.length > capacity) _rung.removeAt(0);
    return true;
  }

  bool hasRung(String meetingId) => _rung.contains(meetingId);

  /// Remembers which shade notification belongs to the meeting, so joining
  /// or dismissing can take it away (which also stops its sound).
  void track(String meetingId, String notificationId) =>
      (_notifications[meetingId] ??= {}).add(notificationId);

  /// The notifications to remove for [meetingId] (forgotten afterwards).
  Set<String> release(String meetingId) =>
      _notifications.remove(meetingId) ?? <String>{};

  List<String> export() => List.unmodifiable(_rung);

  void load(Iterable<String> ids) {
    for (final id in ids) {
      if (!_rung.contains(id)) _rung.add(id);
    }
    while (_rung.length > capacity) {
      _rung.removeAt(0);
    }
  }
}

/// What opening a meeting from its start alert should do.
enum MeetingOpenCheck { join, notAvailable, ended, notStarted }

/// Decides from the meeting as the server returns it to this user (row-level
/// security: null means it is gone or they may no longer join).
MeetingOpenCheck checkMeetingForJoin(Meeting? m) {
  if (m == null) return MeetingOpenCheck.notAvailable;
  return switch (m.status) {
    MeetingStatus.live => MeetingOpenCheck.join,
    MeetingStatus.ended || MeetingStatus.cancelled => MeetingOpenCheck.ended,
    MeetingStatus.scheduled => MeetingOpenCheck.notStarted,
  };
}

String meetingOpenMessage(MeetingOpenCheck c) => switch (c) {
      MeetingOpenCheck.notAvailable =>
        'This meeting is no longer available to you.',
      MeetingOpenCheck.ended => 'This meeting has already ended.',
      MeetingOpenCheck.notStarted => 'This meeting has not started yet.',
      MeetingOpenCheck.join => '',
    };
