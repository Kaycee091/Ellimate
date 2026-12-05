import 'dart:io';

import 'package:ellimate/shared/models/meeting.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _row({
  String id = 'm1',
  String status = 'scheduled',
  String kind = 'voice',
  String audience = 'all',
  String? host = 'host',
  String? scheduledAt = '2026-12-05T18:00:00Z',
  String? startedAt,
  String? endedAt,
  String createdAt = '2026-12-01T09:00:00Z',
  List<Object>? invitees,
  List<Object>? participants,
}) =>
    {
      'id': id,
      'apartment_id': 'apt',
      'host_id': host,
      'title': 'House rules',
      'description': null,
      'kind': kind,
      'audience': audience,
      'status': status,
      'scheduled_at': scheduledAt,
      'started_at': startedAt,
      'ended_at': endedAt,
      'created_at': createdAt,
      if (invitees != null) 'meeting_invitees': invitees,
      if (participants != null) 'meeting_participants': participants,
    };

void main() {
  group('Meeting model', () {
    test('parses a row with invitees and attendance', () {
      final m = Meeting.fromJson(_row(
        status: 'live',
        kind: 'video',
        audience: 'invited',
        startedAt: '2026-12-05T18:01:00Z',
        invitees: [
          {'user_id': 'host'},
          {'user_id': 'ana'},
        ],
        participants: [
          {'user_id': 'host', 'joined_at': '2026-12-05T18:01:00Z', 'left_at': null},
          // Ana rejoined: two records, still one person.
          {'user_id': 'ana', 'joined_at': '2026-12-05T18:02:00Z', 'left_at': '2026-12-05T18:03:00Z'},
          {'user_id': 'ana', 'joined_at': '2026-12-05T18:04:00Z', 'left_at': null},
          {'user_id': 'bo', 'joined_at': '2026-12-05T18:02:00Z', 'left_at': '2026-12-05T18:05:00Z'},
        ],
      ));
      expect(m.isLive, isTrue);
      expect(m.isVideo, isTrue);
      expect(m.audience, MeetingAudience.invited);
      expect(m.invitees, ['host', 'ana']);
      expect(m.participantCount, 2); // host + ana now
      expect(m.attendees, {'host', 'ana', 'bo'}); // history
    });

    test('unknown values fall back safely; deleted host is kept as null', () {
      final m = Meeting.fromJson(_row(status: 'weird', kind: 'hologram', host: null));
      expect(m.status, MeetingStatus.ended);
      expect(m.kind, MeetingKind.voice);
      expect(m.hostId, isNull);
      expect(m.isHost(null), isFalse);
    });

    test('the host can start from 15 minutes before, others never', () {
      final m = Meeting.fromJson(_row(scheduledAt: '2026-12-05T18:00:00Z'));
      final early = DateTime.utc(2026, 12, 5, 17, 40);
      final window = DateTime.utc(2026, 12, 5, 17, 46);
      expect(m.canStart('host', early), isFalse);
      expect(m.canStart('host', window), isTrue);
      expect(m.canStart('ana', window), isFalse);
      final live = Meeting.fromJson(_row(status: 'live'));
      expect(live.canStart('host', window), isFalse);
    });

    test('host or admin may manage', () {
      final m = Meeting.fromJson(_row());
      expect(m.canManage('host', isAdmin: false), isTrue);
      expect(m.canManage('ana', isAdmin: true), isTrue);
      expect(m.canManage('ana', isAdmin: false), isFalse);
    });
  });

  test('sections: live newest first, upcoming soonest first, past newest first',
      () {
    final s = groupMeetings([
      Meeting.fromJson(_row(id: 'later', scheduledAt: '2026-12-09T10:00:00Z')),
      Meeting.fromJson(_row(id: 'sooner', scheduledAt: '2026-12-06T10:00:00Z')),
      Meeting.fromJson(_row(id: 'live1', status: 'live', startedAt: '2026-12-05T10:00:00Z')),
      Meeting.fromJson(_row(id: 'live2', status: 'live', startedAt: '2026-12-05T11:00:00Z')),
      Meeting.fromJson(_row(id: 'old', status: 'ended', endedAt: '2026-12-01T10:00:00Z')),
      Meeting.fromJson(_row(id: 'cancelled', status: 'cancelled', scheduledAt: '2026-12-04T10:00:00Z')),
    ]);
    expect(s.live.map((m) => m.id), ['live2', 'live1']);
    expect(s.upcoming.map((m) => m.id), ['sooner', 'later']);
    expect(s.past.map((m) => m.id), ['cancelled', 'old']);
    expect(groupMeetings(const []).isEmpty, isTrue);
  });

  test('server error codes become readable messages', () {
    expect(meetingErrorMessage('PostgrestException(message: meeting_not_found)'),
        contains('not available'));
    expect(meetingErrorMessage('{"error":"livekit_not_configured"}'),
        contains('not set up'));
    expect(meetingErrorMessage('meeting_too_early'), contains('15 minutes'));
    expect(meetingErrorMessage('meeting_already_live'), contains('already hosting'));
    expect(meetingErrorMessage('SocketException: Failed host lookup'),
        contains('No connection'));
    expect(meetingErrorMessage('boom'), 'Something went wrong. Please try again.');
  });

  group('security boundaries (source checks)', () {
    final libFiles = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));

    test('no LiveKit secret or service-role key in the app', () {
      for (final f in libFiles) {
        final s = f.readAsStringSync();
        expect(s, isNot(contains('LIVEKIT_API_SECRET')), reason: f.path);
        expect(s, isNot(contains('LIVEKIT_API_KEY')), reason: f.path);
        expect(s.toLowerCase(), isNot(contains('service_role')), reason: f.path);
      }
    });

    test('room tokens only come from the meeting-token function', () {
      final repo = File('lib/features/meetings/data/meetings_repository.dart')
          .readAsStringSync();
      expect(repo, contains("functions.invoke('meeting-token'"));
      // Attendance is recorded by the server when it issues the token.
      expect(repo, isNot(contains("from('meeting_participants').insert")));
      final fn = File('supabase/functions/meeting-token/index.ts').readAsStringSync();
      expect(fn, contains('app_join_meeting'));
      expect(fn, contains('auth.getUser'));
      expect(fn, contains('livekit_not_configured'));
    });

    test('migration 011 keeps RLS on and lets clients change nothing directly',
        () {
      final sql = File('supabase/migrations/011_voice_notes_and_meetings.sql')
          .readAsStringSync();
      for (final t in ['meetings', 'meeting_invitees', 'meeting_participants']) {
        expect(sql, contains('ALTER TABLE public.$t ENABLE ROW LEVEL SECURITY'),
            reason: t);
      }
      expect(sql, isNot(contains('DISABLE ROW LEVEL SECURITY')));
      expect(sql, contains('app_security.can_join_meeting'));
      // The voice-notes bucket is private: listening uses signed URLs.
      expect(RegExp(r"'voice-notes',\s*'voice-notes',\s*false").hasMatch(sql),
          isTrue);
    });

    test('camera is asked only for video meetings, the mic before joining', () {
      final room = File('lib/features/meetings/presentation/meeting_room_screen.dart')
          .readAsStringSync();
      expect(room, contains('Permission.camera'));
      expect(room, contains('if (conn.kind == MeetingKind.video) await _setCamera(true)'));
      expect(room, contains("purpose: 'take part in meetings'"));
    });
  });

  group('navigation', () {
    final router = File('lib/app/router.dart').readAsStringSync();
    final shell =
        File('lib/features/home/presentation/main_shell.dart').readAsStringSync();

    test('Meetings is one tab in the main navigation', () {
      expect(RegExp("'Meetings'").allMatches(shell), hasLength(1));
      expect(shell, contains("context.go('/meetings')"));
      expect(shell, contains("startsWith('/meetings')) return 3"));
      // The existing tabs are all still there.
      for (final t in ['Home', 'Laundry', 'Chat', 'Updates', 'Profile']) {
        expect(shell, contains("'$t'"), reason: t);
      }
      expect(shell, contains('VoiceNoteMiniPlayer'));
    });

    test('meeting routes exist (list, new, details, edit, room)', () {
      expect(router, contains("path: '/meetings'"));
      for (final p in ["path: 'new'", "path: ':id'", "path: 'edit'", "path: 'room'"]) {
        expect(router, contains(p), reason: p);
      }
      expect(router, contains('MeetingRoomScreen('));
    });

    test('meeting notifications open the meeting', () {
      final sql = File('supabase/migrations/011_voice_notes_and_meetings.sql')
          .readAsStringSync();
      expect(sql, contains("'/meetings/'"));
    });
  });
}
