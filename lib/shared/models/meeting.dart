/// Apartment meetings (migration 011).
enum MeetingKind { voice, video }

enum MeetingAudience { all, invited }

enum MeetingStatus { scheduled, live, ended, cancelled }

T _enumByName<T extends Enum>(List<T> values, Object? name, T fallback) {
  for (final v in values) {
    if (v.name == name) return v;
  }
  return fallback;
}

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;

class MeetingAttendance {
  const MeetingAttendance({
    required this.userId,
    required this.joinedAt,
    this.leftAt,
  });

  final String? userId;
  final DateTime joinedAt;
  final DateTime? leftAt;

  bool get isPresent => leftAt == null;

  factory MeetingAttendance.fromJson(Map<String, dynamic> j) =>
      MeetingAttendance(
        userId: j['user_id'] as String?,
        joinedAt: DateTime.parse(j['joined_at'] as String),
        leftAt: _date(j['left_at']),
      );
}

class Meeting {
  const Meeting({
    required this.id,
    required this.apartmentId,
    required this.hostId,
    required this.title,
    this.description,
    required this.kind,
    required this.audience,
    required this.status,
    this.scheduledAt,
    this.startedAt,
    this.endedAt,
    required this.createdAt,
    this.invitees = const [],
    this.attendance = const [],
  });

  final String id;
  final String apartmentId;

  /// Null if the host's account was deleted (the record is kept).
  final String? hostId;
  final String title;
  final String? description;
  final MeetingKind kind;
  final MeetingAudience audience;
  final MeetingStatus status;
  final DateTime? scheduledAt;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final DateTime createdAt;
  final List<String> invitees;
  final List<MeetingAttendance> attendance;

  bool get isLive => status == MeetingStatus.live;
  bool get isScheduled => status == MeetingStatus.scheduled;
  bool get isOver =>
      status == MeetingStatus.ended || status == MeetingStatus.cancelled;
  bool get isVideo => kind == MeetingKind.video;

  /// People in the meeting right now (one per person).
  int get participantCount => attendance
      .where((a) => a.isPresent && a.userId != null)
      .map((a) => a.userId)
      .toSet()
      .length;

  /// Everyone who joined at some point.
  Set<String> get attendees =>
      {for (final a in attendance) if (a.userId != null) a.userId!};

  bool isHost(String? userId) => userId != null && hostId == userId;

  /// The host may start a scheduled meeting from 15 minutes before.
  bool canStart(String? userId, DateTime now) =>
      isScheduled &&
      isHost(userId) &&
      (scheduledAt == null ||
          !scheduledAt!.isAfter(now.add(const Duration(minutes: 15))));

  /// Host or an apartment admin.
  bool canManage(String? userId, {required bool isAdmin}) =>
      isHost(userId) || isAdmin;

  /// When it is (or was) meant to happen, for sorting and display.
  DateTime get when => startedAt ?? scheduledAt ?? createdAt;

  factory Meeting.fromJson(Map<String, dynamic> j) {
    final inv = j['invitees'] ?? j['meeting_invitees'];
    final att = j['meeting_participants'];
    return Meeting(
      id: j['id'] as String,
      apartmentId: j['apartment_id'] as String,
      hostId: j['host_id'] as String?,
      title: (j['title'] as String?) ?? 'Meeting',
      description: j['description'] as String?,
      kind: _enumByName(MeetingKind.values, j['kind'], MeetingKind.voice),
      audience:
          _enumByName(MeetingAudience.values, j['audience'], MeetingAudience.all),
      status: _enumByName(MeetingStatus.values, j['status'], MeetingStatus.ended),
      scheduledAt: _date(j['scheduled_at']),
      startedAt: _date(j['started_at']),
      endedAt: _date(j['ended_at']),
      createdAt: _date(j['created_at']) ?? DateTime.now().toUtc(),
      invitees: inv is List
          ? [
              for (final i in inv)
                if (i is String)
                  i
                else if (i is Map && i['user_id'] is String)
                  i['user_id'] as String
            ]
          : const [],
      attendance: att is List
          ? [
              for (final a in att)
                if (a is Map)
                  MeetingAttendance.fromJson(Map<String, dynamic>.from(a))
            ]
          : const [],
    );
  }
}

/// The Meetings page: live now, upcoming (soonest first), past (newest
/// first). Scheduled meetings stay "upcoming" until the server closes them.
class MeetingSections {
  const MeetingSections(this.live, this.upcoming, this.past);
  final List<Meeting> live;
  final List<Meeting> upcoming;
  final List<Meeting> past;

  bool get isEmpty => live.isEmpty && upcoming.isEmpty && past.isEmpty;
}

MeetingSections groupMeetings(Iterable<Meeting> meetings) {
  final live = <Meeting>[];
  final upcoming = <Meeting>[];
  final past = <Meeting>[];
  for (final m in meetings) {
    switch (m.status) {
      case MeetingStatus.live:
        live.add(m);
      case MeetingStatus.scheduled:
        upcoming.add(m);
      case MeetingStatus.ended:
      case MeetingStatus.cancelled:
        past.add(m);
    }
  }
  live.sort((a, b) => b.when.compareTo(a.when));
  upcoming.sort((a, b) => a.when.compareTo(b.when));
  past.sort((a, b) =>
      (b.endedAt ?? b.when).compareTo(a.endedAt ?? a.when));
  return MeetingSections(live, upcoming, past);
}

/// Readable error for the meeting RPCs and the token function.
String meetingErrorMessage(Object error) {
  final s = error.toString();
  const map = {
    'meeting_time_invalid': 'Pick a time in the future (within a year).',
    'meeting_invalid_invitee': 'Only roommates can be invited.',
    'meeting_no_invitees': 'Invite at least one roommate.',
    'meeting_invalid': 'Check the title, description and meeting type.',
    'meeting_not_found': 'This meeting is not available to you.',
    'meeting_not_live': 'This meeting has not started or has ended.',
    'meeting_not_editable': 'This meeting can no longer be changed.',
    'meeting_too_early': 'You can start it up to 15 minutes before its time.',
    'meeting_already_live': 'You are already hosting a live meeting.',
    'livekit_not_configured':
        'Live calls are not set up yet. Ask the app owner to configure LiveKit.',
    'calls_not_allowed':
        'Only admins can start calls in this apartment right now.',
    'unauthorized': 'Only the host or an admin can do that.',
  };
  for (final e in map.entries) {
    if (s.contains(e.key)) return e.value;
  }
  if (s.contains('SocketException') ||
      s.contains('Failed host lookup') ||
      s.contains('ClientException')) {
    return 'No connection. Check your internet and try again.';
  }
  return 'Something went wrong. Please try again.';
}
