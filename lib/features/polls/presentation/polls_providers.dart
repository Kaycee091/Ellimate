import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/poll.dart';
import '../data/polls_repository.dart';

/// The apartment's polls, kept live with Realtime. Expired polls are
/// closed by the server; the list refreshes when the next one expires.
final pollsProvider =
    StateNotifierProvider<PollsNotifier, AsyncValue<List<Poll>>>((ref) {
  ref.watch(currentUserIdProvider);
  final apartmentId =
      ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  return PollsNotifier(ref, apartmentId);
});

/// One poll (from the list, or loaded on its own when opened from a
/// notification before the list exists).
final pollProvider =
    FutureProvider.autoDispose.family<Poll, String>((ref, id) async {
  final list = ref.watch(pollsProvider).valueOrNull;
  final found = list?.where((p) => p.id == id).firstOrNull;
  if (found != null) return found;
  return ref.read(pollsRepositoryProvider).fetchPoll(id);
});

/// Results and the user's own vote. Reloads whenever the poll changes
/// (a vote is cast, it opens or closes).
final pollResultsProvider =
    FutureProvider.autoDispose.family<PollResults, String>((ref, id) async {
  ref.watch(pollsProvider.select((s) {
    final p = s.valueOrNull?.where((p) => p.id == id).firstOrNull;
    return p == null ? null : '${p.updatedAt}|${p.status}|${p.totalVotes}';
  }));
  return ref.read(pollsRepositoryProvider).fetchResults(id);
});

final pollCategoriesProvider =
    FutureProvider.autoDispose<List<PollCustomCategory>>((ref) async {
  final apartmentId =
      ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  if (apartmentId == null) return const [];
  return ref.read(pollsRepositoryProvider).fetchCategories(apartmentId);
});

/// Open polls the user has not voted in yet (for the Home badge).
final openPollsCountProvider = Provider<int>((ref) {
  final polls = ref.watch(pollsProvider).valueOrNull ?? const [];
  final now = ServerClock.now();
  return polls.where((p) => p.isOpen(now)).length;
});

class PollsNotifier extends StateNotifier<AsyncValue<List<Poll>>> {
  PollsNotifier(this._ref, this._apartmentId)
      : _client = _ref.read(supabaseClientProvider),
        super(const AsyncValue.loading()) {
    _init();
  }

  final Ref _ref;
  final String? _apartmentId;
  final SupabaseClient _client;
  RealtimeChannel? _channel;
  Timer? _expiryTimer;

  PollsRepository get _repo => _ref.read(pollsRepositoryProvider);

  Future<void> _init() async {
    if (_apartmentId == null) {
      state = const AsyncValue.data([]);
      return;
    }
    await refresh();
    if (!mounted) return;
    _channel = _repo.subscribe(
      apartmentId: _apartmentId,
      onChange: _onChange,
    );
  }

  Future<void> refresh() async {
    final id = _apartmentId;
    if (id == null) return;
    try {
      final polls = await _repo.fetchPolls(id);
      if (!mounted) return;
      state = AsyncValue.data(polls);
      _scheduleExpiry(polls);
    } catch (e, st) {
      if (mounted && state.valueOrNull == null) {
        state = AsyncValue.error(e, st);
      }
    }
  }

  /// Refresh just after the next open poll expires, so it shows as closed
  /// and members get the results without reopening the screen.
  void _scheduleExpiry(List<Poll> polls) {
    _expiryTimer?.cancel();
    final now = ServerClock.now();
    final next = polls
        .where((p) => p.status == PollStatus.active && p.expiresAt != null)
        .map((p) => p.expiresAt!)
        .where((t) => t.isAfter(now))
        .fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
    if (next == null) return;
    var wait = next.difference(now) + const Duration(seconds: 2);
    if (wait > const Duration(hours: 6)) wait = const Duration(hours: 6);
    _expiryTimer = Timer(wait, refresh);
  }

  void _onChange(PostgresChangePayload payload) async {
    if (!mounted) return;
    final list = [...state.valueOrNull ?? const <Poll>[]];
    switch (payload.eventType) {
      case PostgresChangeEvent.delete:
        final id = payload.oldRecord['id'];
        state = AsyncValue.data(list.where((p) => p.id != id).toList());
      case PostgresChangeEvent.insert:
      case PostgresChangeEvent.update:
        final row = payload.newRecord;
        final id = row['id'] as String?;
        if (id == null) return;
        final i = list.indexWhere((p) => p.id == id);
        // Options or category may have changed: load the full poll
        Poll poll;
        try {
          poll = await _repo.fetchPoll(id);
        } catch (_) {
          if (i < 0) return;
          poll = list[i].mergeRow(row);
        }
        if (!mounted) return;
        final current = [...state.valueOrNull ?? const <Poll>[]];
        final j = current.indexWhere((p) => p.id == id);
        if (j >= 0) {
          current[j] = poll;
        } else {
          current.insert(0, poll);
        }
        current.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        state = AsyncValue.data(current);
        _scheduleExpiry(current);
      default:
        break;
    }
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    final c = _channel;
    if (c != null) _client.removeChannel(c);
    super.dispose();
  }
}

/// Polls the user voted in (refreshed when any poll changes).
final myVotedPollsProvider =
    FutureProvider.autoDispose<Set<String>>((ref) async {
  final userId = ref.watch(currentUserIdProvider);
  if (userId == null) return {};
  ref.watch(pollsProvider.select((s) => s.valueOrNull
      ?.map((p) => '${p.id}:${p.totalVotes}:${p.updatedAt}')
      .join(',')));
  return ref.read(pollsRepositoryProvider).fetchMyVotedPollIds(userId);
});
