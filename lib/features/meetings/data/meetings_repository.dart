import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_exception.dart';
import '../../../shared/models/meeting.dart';

/// What the app needs to connect to a meeting room.
class MeetingConnection {
  const MeetingConnection({
    required this.url,
    required this.token,
    required this.isHost,
    required this.kind,
    required this.title,
  });
  final String url;
  final String token;
  final bool isHost;
  final MeetingKind kind;
  final String title;
}

/// Meetings are read with RLS (only the ones the user may join) and changed
/// only through database functions; room tokens come from the
/// meeting-token Edge Function. No secrets live in the app.
class MeetingsRepository {
  MeetingsRepository(this._supabase);
  final SupabaseClient _supabase;

  static const _select =
      '*, meeting_invitees(user_id), meeting_participants(user_id, joined_at, left_at)';

  Never _fail(Object e) =>
      throw AppException(message: meetingErrorMessage(e), originalError: e);

  Future<List<Meeting>> fetchMeetings(String apartmentId, {int limit = 60}) async {
    try {
      final rows = await _supabase
          .from('meetings')
          .select(_select)
          .eq('apartment_id', apartmentId)
          .order('created_at', ascending: false)
          .limit(limit);
      return [
        for (final r in rows as List) Meeting.fromJson(Map<String, dynamic>.from(r as Map))
      ];
    } catch (e) {
      _fail(e);
    }
  }

  Future<Meeting?> fetchMeeting(String id) async {
    try {
      final row =
          await _supabase.from('meetings').select(_select).eq('id', id).maybeSingle();
      return row == null ? null : Meeting.fromJson(row);
    } catch (e) {
      _fail(e);
    }
  }

  Future<String> create({
    required String apartmentId,
    required String title,
    String? description,
    required MeetingKind kind,
    required MeetingAudience audience,
    List<String> invitees = const [],
    DateTime? scheduledAt,
  }) async {
    try {
      final data = await _supabase.rpc('create_meeting', params: {
        'p_apartment_id': apartmentId,
        'p_title': title.trim(),
        'p_kind': kind.name,
        'p_audience': audience.name,
        'p_invitees': audience == MeetingAudience.invited ? invitees : null,
        'p_scheduled_at': scheduledAt?.toUtc().toIso8601String(),
        'p_description': description?.trim(),
      });
      return (data as Map)['id'] as String;
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> update({
    required String meetingId,
    required String title,
    String? description,
    required MeetingKind kind,
    required MeetingAudience audience,
    List<String> invitees = const [],
    required DateTime scheduledAt,
  }) async {
    try {
      await _supabase.rpc('update_meeting', params: {
        'p_meeting_id': meetingId,
        'p_title': title.trim(),
        'p_kind': kind.name,
        'p_audience': audience.name,
        'p_invitees': audience == MeetingAudience.invited ? invitees : null,
        'p_scheduled_at': scheduledAt.toUtc().toIso8601String(),
        'p_description': description?.trim(),
      });
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> cancel(String meetingId) async {
    try {
      await _supabase.rpc('cancel_meeting', params: {'p_meeting_id': meetingId});
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> start(String meetingId) async {
    try {
      await _supabase.rpc('start_meeting', params: {'p_meeting_id': meetingId});
    } catch (e) {
      _fail(e);
    }
  }

  /// Ends the meeting for everyone. The Edge Function also closes the
  /// LiveKit room; if it is not deployed, the database still ends the
  /// meeting and every app leaves when it sees the change.
  Future<void> endForEveryone(String meetingId) async {
    try {
      await _supabase.functions.invoke('meeting-token',
          body: {'meeting_id': meetingId, 'action': 'end'});
    } on FunctionException catch (e) {
      final d = '${e.details}';
      // Refused by the server: say why. Function missing or LiveKit not
      // configured: end it in the database anyway.
      if (e.status == 403 || d.contains('meeting_not_found')) _fail(d);
      await _endInDatabase(meetingId);
    } catch (_) {
      await _endInDatabase(meetingId);
    }
  }

  Future<void> _endInDatabase(String meetingId) async {
    try {
      await _supabase.rpc('end_meeting', params: {'p_meeting_id': meetingId});
    } catch (e) {
      _fail(e);
    }
  }

  /// Records that the user left (best effort: the server also closes
  /// attendance when the meeting ends).
  Future<void> leave(String meetingId) async {
    try {
      await _supabase.rpc('leave_meeting', params: {'p_meeting_id': meetingId});
    } catch (_) {}
  }

  /// A short-lived room token, issued only to members allowed to join.
  Future<MeetingConnection> join(String meetingId) async {
    try {
      final res = await _supabase.functions.invoke('meeting-token',
          body: {'meeting_id': meetingId, 'action': 'join'});
      final d = Map<String, dynamic>.from(res.data as Map);
      return MeetingConnection(
        url: d['url'] as String,
        token: d['token'] as String,
        isHost: d['is_host'] == true,
        kind: d['kind'] == 'video' ? MeetingKind.video : MeetingKind.voice,
        title: (d['title'] as String?) ?? 'Meeting',
      );
    } on FunctionException catch (e) {
      final d = '${e.details}';
      _fail(e.status == 404 && !d.contains('meeting_not_found')
          ? 'livekit_not_configured'
          : d);
    } catch (e) {
      _fail(e);
    }
  }
}
