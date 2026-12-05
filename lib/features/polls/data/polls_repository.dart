import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_exception.dart';
import '../../../shared/models/poll.dart';

/// The difference between the server's clock and this phone's, learnt from
/// poll results, so expiry is judged by server time (a wrong phone clock
/// cannot keep a poll open).
class ServerClock {
  ServerClock._();
  static Duration _offset = Duration.zero;

  static void sync(DateTime serverTime) {
    _offset = serverTime.toUtc().difference(DateTime.now().toUtc());
  }

  static DateTime now() => DateTime.now().toUtc().add(_offset);
}

class PollsRepository {
  PollsRepository(this._supabase);

  final SupabaseClient _supabase;

  static const _select =
      '*, poll_options(id, label, position), poll_categories(name)';

  Never _fail(Object e, String fallback) {
    if (e is AppException) throw e;
    final raw = e is PostgrestException ? '${e.code} ${e.message}' : '$e';
    final m = raw.toLowerCase();
    String? msg;
    if (m.contains('pgrst202') ||
        m.contains('pgrst205') ||
        m.contains('42p01') ||
        m.contains('could not find the function') ||
        m.contains('could not find the table')) {
      msg = 'Polls need the latest database update (migration 009).';
    } else if (m.contains('vote_locked')) {
      msg = 'This poll does not allow changing your vote.';
    } else if (m.contains('poll_closed')) {
      msg = 'Voting has ended for this poll.';
    } else if (m.contains('poll_not_found')) {
      msg = 'This poll is no longer available.';
    } else if (m.contains('poll_has_votes')) {
      msg = 'People have already voted: the options and voting rules can no '
          'longer change. You can still edit the title, description, '
          'category and closing time.';
    } else if (m.contains('poll_invalid_options')) {
      msg = 'Add 2 to 10 different options (up to 100 characters each).';
    } else if (m.contains('poll_expiry_in_past')) {
      msg = 'The closing time must be in the future.';
    } else if (m.contains('poll_invalid_category')) {
      msg = 'Choose a category.';
    } else if (m.contains('poll_invalid_details')) {
      msg = 'Check the title (up to 150 characters) and description '
          '(up to 1000).';
    } else if (m.contains('poll_invalid_option')) {
      msg = 'That option is no longer part of the poll.';
    } else if (m.contains('poll_not_active')) {
      msg = 'Only an open poll can be closed.';
    } else if (m.contains('unauthorized')) {
      msg = "You don't have permission to change this poll. Ask an admin.";
    } else if (m.contains('23505') || m.contains('duplicate key')) {
      msg = 'A category with this name already exists.';
    } else if (m.contains('socket') ||
        m.contains('failed host lookup') ||
        m.contains('failed to fetch')) {
      throw const NetworkException();
    }
    throw DatabaseException(message: msg ?? fallback, originalError: e);
  }

  /// Closes expired polls on the server, then lists the apartment's polls.
  Future<List<Poll>> fetchPolls(String apartmentId) async {
    try {
      try {
        await _supabase
            .rpc('refresh_polls', params: {'p_apartment_id': apartmentId});
      } catch (_) {
        // pg_cron closes them anyway
      }
      final data = await _supabase
          .from('polls')
          .select(_select)
          .eq('apartment_id', apartmentId)
          .order('created_at', ascending: false)
          .limit(200);
      return (data as List)
          .map((p) => Poll.fromJson(Map<String, dynamic>.from(p as Map)))
          .toList();
    } catch (e) {
      _fail(e, 'Unable to load polls.');
    }
  }

  Future<Poll> fetchPoll(String pollId) async {
    try {
      final data = await _supabase
          .from('polls')
          .select(_select)
          .eq('id', pollId)
          .maybeSingle();
      if (data == null) {
        throw const NotFoundException(
            message: 'This poll is no longer available.');
      }
      return Poll.fromJson(data);
    } catch (e) {
      _fail(e, 'Unable to load the poll.');
    }
  }

  Future<PollResults> fetchResults(String pollId) async {
    try {
      final data = await _supabase
          .rpc('get_poll_results', params: {'p_poll_id': pollId});
      final r = PollResults.fromJson(Map<String, dynamic>.from(data as Map));
      ServerClock.sync(r.serverTime);
      return r;
    } catch (e) {
      _fail(e, 'Unable to load the results.');
    }
  }

  Future<void> vote(String pollId, String optionId) async {
    try {
      await _supabase.rpc('cast_poll_vote', params: {
        'p_poll_id': pollId,
        'p_option_id': optionId,
      });
    } catch (e) {
      _fail(e, 'Unable to save your vote. Please try again.');
    }
  }

  /// Creates ([pollId] null) or updates a poll. [activate] opens a draft
  /// (members are notified). Returns the poll id.
  Future<String> savePoll({
    required String apartmentId,
    String? pollId,
    required String title,
    String? description,
    required List<String> options,
    required PollCategory category,
    String? customCategoryId,
    required bool isAnonymous,
    required bool allowVoteChange,
    required ResultsVisibility resultsVisibility,
    DateTime? expiresAt,
    bool activate = false,
  }) async {
    try {
      final id = await _supabase.rpc('save_poll', params: {
        'p_apartment_id': apartmentId,
        'p_poll_id': pollId,
        'p_title': title.trim(),
        'p_description': description?.trim(),
        'p_options': options.map((o) => o.trim()).toList(),
        'p_category': category.key,
        'p_custom_category_id':
            category == PollCategory.custom ? customCategoryId : null,
        'p_is_anonymous': isAnonymous,
        'p_allow_vote_change': allowVoteChange,
        'p_results_visibility': resultsVisibility.key,
        'p_expires_at': expiresAt?.toUtc().toIso8601String(),
        'p_activate': activate,
      });
      return id as String;
    } catch (e) {
      _fail(e, 'Unable to save the poll. Please try again.');
    }
  }

  Future<void> setStatus(String pollId, PollStatus status) async {
    try {
      await _supabase.rpc('set_poll_status', params: {
        'p_poll_id': pollId,
        'p_status': status.name,
      });
    } catch (e) {
      _fail(e, 'Unable to update the poll. Please try again.');
    }
  }

  Future<void> deletePoll(String pollId) async {
    try {
      await _supabase.rpc('delete_poll', params: {'p_poll_id': pollId});
    } catch (e) {
      _fail(e, 'Unable to delete the poll. Please try again.');
    }
  }

  Future<List<PollCustomCategory>> fetchCategories(String apartmentId) async {
    try {
      final data = await _supabase
          .from('poll_categories')
          .select('id, name')
          .eq('apartment_id', apartmentId)
          .order('name');
      return (data as List)
          .map((c) =>
              PollCustomCategory.fromJson(Map<String, dynamic>.from(c as Map)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<PollCustomCategory> addCategory(
      String apartmentId, String userId, String name) async {
    try {
      final data = await _supabase
          .from('poll_categories')
          .insert({
            'apartment_id': apartmentId,
            'name': name.trim(),
            'created_by': userId,
          })
          .select('id, name')
          .single();
      return PollCustomCategory.fromJson(data);
    } catch (e) {
      _fail(e, 'Unable to add the category.');
    }
  }

  /// Poll rows of the apartment (new, edited, vote counts, closing).
  RealtimeChannel subscribe({
    required String apartmentId,
    required void Function(PostgresChangePayload payload) onChange,
  }) {
    return _supabase
        .channel('polls:$apartmentId:${DateTime.now().microsecondsSinceEpoch}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'polls',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'apartment_id',
            value: apartmentId,
          ),
          callback: onChange,
        )
        .subscribe();
  }
}

extension MyPollVotes on PollsRepository {
  /// Poll ids the user has voted in (each member sees only their own votes).
  Future<Set<String>> fetchMyVotedPollIds(String userId) async {
    try {
      final data = await _supabase
          .from('poll_votes')
          .select('poll_id')
          .eq('user_id', userId);
      return {for (final r in data as List) r['poll_id'] as String};
    } catch (_) {
      return {};
    }
  }
}
