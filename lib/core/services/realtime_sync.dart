import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/apartment/presentation/invite_share.dart';
import '../../features/auth/domain/auth_providers.dart';
import '../../features/chat/presentation/chat_screen.dart'
    show chatMessagesProvider, chatUnreadCountProvider, readReceiptsSettingProvider;
import '../../features/chores/presentation/chores_screen.dart'
    show choresProvider, choreCategoriesProvider;
import '../../features/expenses/presentation/expenses_screen.dart'
    show expensesProvider;
import '../../features/laundry/presentation/laundry_screen.dart'
    show laundryBookingsProvider;
import '../../features/laundry/presentation/laundry_history_screen.dart'
    show laundryHistoryProvider;
import '../../features/meetings/presentation/meetings_screen.dart'
    show meetingsProvider;
import '../../features/polls/presentation/polls_providers.dart'
    show pollsProvider, pollCategoriesProvider;
import '../../features/roommates/presentation/roommates_screen.dart';
import '../../features/settings/presentation/activity_screen.dart';
import '../../features/settings/presentation/notifications_settings_screen.dart'
    show notifPrefsProvider;
import '../../features/updates/presentation/updates_screen.dart'
    show updatesProvider;
import 'app_sync.dart';
import 'providers.dart';
import 'sync_logic.dart';

/// Tables kept live for the current apartment, filtered by apartment_id.
/// Realtime also checks each row against the user's RLS policies.
const _apartmentTables = [
  'apartment_members',
  'apartment_activity',
  'laundry_bookings',
  'chores',
  'chore_completions',
  'chore_categories',
  'apartment_updates',
  'expenses',
  'poll_categories',
];

/// Child tables without an apartment_id column: RLS limits the events to
/// rows of the user's own apartment.
const _childTables = ['chore_assignees', 'expense_shares', 'expense_payments'];

/// The user's own settings, changed on another device.
const _userTables = ['notification_preferences', 'user_settings'];

/// Reloads the data behind [topics] (database-confirmed state wins over
/// anything shown before).
void applySyncTopics(Ref ref, Set<SyncTopic> topics) {
  for (final t in topics) {
    switch (t) {
      case SyncTopic.membership:
        invalidateApartmentData(ref.invalidate);
        ref.invalidate(memberPermissionsProvider);
      case SyncTopic.apartment:
        ref.invalidate(currentApartmentProvider);
      case SyncTopic.roommates:
        ref.invalidate(roommatesProvider);
      case SyncTopic.invite:
        ref.invalidate(inviteInfoProvider);
      case SyncTopic.activity:
        ref.invalidate(apartmentActivityProvider);
      case SyncTopic.laundry:
        ref.invalidate(laundryBookingsProvider);
        ref.invalidate(laundryHistoryProvider);
      case SyncTopic.chores:
        ref.invalidate(choresProvider);
      case SyncTopic.choreCategories:
        ref.invalidate(choreCategoriesProvider);
      case SyncTopic.updates:
        ref.invalidate(updatesProvider);
      case SyncTopic.expenses:
        ref.invalidate(expensesProvider);
      case SyncTopic.pollCategories:
        ref.invalidate(pollCategoriesProvider);
      case SyncTopic.notificationPrefs:
        ref.invalidate(notifPrefsProvider);
      case SyncTopic.readReceiptsSetting:
        ref.invalidate(readReceiptsSettingProvider);
    }
  }
}

/// Reloads everything apartment-scoped: after missed events (back from the
/// background, network back, Realtime rejoined). Screens keep showing what
/// they have while the fresh data loads.
void reconcileApartment(Ref ref) {
  applySyncTopics(ref, SyncTopic.values.toSet());
  ref.invalidate(meetingsProvider);
  ref.invalidate(chatUnreadCountProvider);
  // Notifiers with their own incremental Realtime: refresh in place.
  if (ref.exists(pollsProvider)) {
    unawaited(ref.read(pollsProvider.notifier).refresh());
  }
  if (ref.exists(chatMessagesProvider)) {
    unawaited(ref.read(chatMessagesProvider.notifier).refresh());
  }
}

/// Clears every apartment-scoped cache after the user's apartment changed
/// (create, join, leave, removed) so nothing from the previous state shows.
void invalidateApartmentScoped(void Function(ProviderOrFamily) invalidate) {
  invalidateApartmentData(invalidate);
  for (final p in <ProviderOrFamily>[
    memberPermissionsProvider,
    roommatesProvider,
    inviteInfoProvider,
    apartmentActivityProvider,
    laundryBookingsProvider,
    laundryHistoryProvider,
    choresProvider,
    choreCategoriesProvider,
    updatesProvider,
    expensesProvider,
    pollCategoriesProvider,
    meetingsProvider,
    chatUnreadCountProvider,
  ]) {
    invalidate(p);
  }
}

/// Keeps the current apartment's shared data live: one Realtime channel for
/// all of it (chat, polls, meetings and member permissions keep their own
/// incremental channels). Re-subscribes with backoff when the channel fails
/// and reconciles after anything that could have dropped events. Watch it
/// once near the root of the app.
final realtimeSyncProvider = Provider<void>((ref) {
  final userId = ref.watch(currentUserIdProvider);
  final apartmentId =
      ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  if (userId == null || apartmentId == null) return;

  final client = ref.watch(supabaseClientProvider);
  final hub = _ApartmentRealtime(
    ref: ref,
    client: client,
    userId: userId,
    apartmentId: apartmentId,
  );
  hub.start();

  ref.listen(syncPulseProvider, (_, __) => hub.onPulse());
  ref.onDispose(hub.dispose);
});

class _ApartmentRealtime {
  _ApartmentRealtime({
    required this.ref,
    required this.client,
    required this.userId,
    required this.apartmentId,
  });

  final Ref ref;
  final SupabaseClient client;
  final String userId;
  final String apartmentId;

  late final SyncBatcher _batcher = SyncBatcher((topics) {
    if (!_disposed) applySyncTopics(ref, topics);
  });
  final _backoff = ReconnectBackoff();
  final _reconcileThrottle = Throttle(const Duration(seconds: 3));
  RealtimeChannel? _channel;
  Timer? _retry;
  Timer? _readyFallback;
  bool _joined = false;
  bool _ready = false;
  bool _disposed = false;

  void start() {
    _subscribe();
  }

  void _subscribe() {
    if (_disposed) return;
    final old = _channel;
    if (old != null) {
      _channel = null;
      unawaited(client.removeChannel(old));
    }
    _joined = false;
    _ready = false;
    _readyFallback?.cancel();

    final byApartment = PostgresChangeFilter(
      type: PostgresChangeFilterType.eq,
      column: 'apartment_id',
      value: apartmentId,
    );
    final byUser = PostgresChangeFilter(
      type: PostgresChangeFilterType.eq,
      column: 'user_id',
      value: userId,
    );
    // A unique topic: a channel being removed never shares a name with its
    // replacement (that would end the new subscription too).
    final channel = client.channel(
        'apartment-sync:$apartmentId:${DateTime.now().microsecondsSinceEpoch}');
    void on(String table, PostgresChangeEvent event,
        [PostgresChangeFilter? filter]) {
      channel.onPostgresChanges(
        event: event,
        schema: 'public',
        table: table,
        filter: filter,
        callback: _onChange,
      );
    }

    for (final t in _apartmentTables) {
      on(t, PostgresChangeEvent.insert, byApartment);
      if (t == 'apartment_activity') continue; // append-only log
      on(t, PostgresChangeEvent.update, byApartment);
      // Deletions cannot be filtered; they carry only the primary key.
      on(t, PostgresChangeEvent.delete);
    }
    on(
      'apartments',
      PostgresChangeEvent.update,
      PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'id',
          value: apartmentId),
    );
    on('apartments', PostgresChangeEvent.delete);
    for (final t in _childTables) {
      on(t, PostgresChangeEvent.all);
    }
    for (final t in _userTables) {
      on(t, PostgresChangeEvent.insert, byUser);
      on(t, PostgresChangeEvent.update, byUser);
    }

    // "Subscribed" arrives before the database side is listening; changes in
    // between are not delivered. The server says when it really is ready.
    channel.onSystemEvents((payload) {
      if (isPostgresReady(payload)) _onReady(channel);
    });

    _channel = channel;
    channel.subscribe((status, error) => _onStatus(channel, status));
  }

  /// The channel now receives database changes: catch up with anything
  /// that changed before (first join: since the screens loaded; rejoin:
  /// while the connection was down).
  void _onReady(RealtimeChannel channel) {
    if (_disposed || !identical(channel, _channel) || _ready) return;
    _ready = true;
    _readyFallback?.cancel();
    _reconcile(force: true);
  }

  void _onChange(PostgresChangePayload p) {
    if (_disposed) return;
    final topics = topicsForChange(
      table: p.table,
      event: switch (p.eventType) {
        PostgresChangeEvent.insert => 'INSERT',
        PostgresChangeEvent.update => 'UPDATE',
        PostgresChangeEvent.delete => 'DELETE',
        _ => '*',
      },
      newRecord: p.newRecord,
      oldRecord: p.oldRecord,
      userId: userId,
      myMembershipId: ref.read(currentMembershipProvider).valueOrNull?.id,
    );
    _batcher.add(topics);
  }

  void _onStatus(RealtimeChannel channel, RealtimeSubscribeStatus status) {
    if (_disposed || !identical(channel, _channel)) return;
    switch (status) {
      case RealtimeSubscribeStatus.subscribed:
        _joined = true;
        _backoff.reset();
        _retry?.cancel();
        // Normally the server's "ready" system event follows within a
        // second; should it never come, catch up anyway.
        _readyFallback?.cancel();
        _readyFallback =
            Timer(const Duration(seconds: 5), () => _onReady(channel));
      case RealtimeSubscribeStatus.channelError:
      case RealtimeSubscribeStatus.timedOut:
      case RealtimeSubscribeStatus.closed:
        _joined = false;
        _ready = false;
        _readyFallback?.cancel();
        _scheduleRetry();
    }
  }

  void _scheduleRetry() {
    if (_disposed || (_retry?.isActive ?? false)) return;
    final wait = _backoff.next();
    if (kDebugMode) {
      debugPrint('[ElliMate] apartment sync: rejoining in ${wait.inSeconds}s');
    }
    _retry = Timer(wait, _subscribe);
  }

  /// Back from the background or the network returned.
  void onPulse() {
    if (_disposed) return;
    if (!_joined) {
      // Do not wait for the backoff: try now.
      _retry?.cancel();
      _subscribe();
    }
    _reconcile();
  }

  void _reconcile({bool force = false}) {
    if (_disposed) return;
    if (!ref.read(isOnlineProvider)) return; // the network-back pulse retries
    if (!force && !_reconcileThrottle.allow()) return;
    _batcher.flushNow();
    reconcileApartment(ref);
  }

  void dispose() {
    _disposed = true;
    _retry?.cancel();
    _readyFallback?.cancel();
    _batcher.close();
    final c = _channel;
    _channel = null;
    if (c != null) unawaited(client.removeChannel(c));
  }
}
