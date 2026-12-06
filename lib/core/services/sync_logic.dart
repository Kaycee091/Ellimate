import 'dart:async';
import 'dart:math' as math;

/// What a database change can make stale. Each topic maps to the providers
/// that reload (see realtime_sync.dart).
enum SyncTopic {
  /// The user's own membership, role or apartment (and everything scoped
  /// to it): joined, removed, promoted, demoted, apartment deleted.
  membership,

  /// The apartment row itself: name, description, owner, invite settings.
  apartment,
  roommates,
  invite,
  activity,
  laundry,
  chores,
  choreCategories,
  updates,
  expenses,
  pollCategories,
  notificationPrefs,
  readReceiptsSetting,
}

/// Activity entries that change what the user may do or see.
const _membershipActions = {
  'ownership_transferred',
  'admin_promoted',
  'admin_demoted',
  'member_removed',
  'member_left',
};

/// Which data a change on [table] makes stale. Pure, so it is unit tested.
///
/// [event] is `INSERT`, `UPDATE` or `DELETE`. DELETE events carry only the
/// primary key in [oldRecord]; [myMembershipId] (the id of the user's own
/// apartment_members row, when known) tells whether the user was removed.
Set<SyncTopic> topicsForChange({
  required String table,
  required String event,
  required Map<String, dynamic> newRecord,
  required Map<String, dynamic> oldRecord,
  required String userId,
  String? myMembershipId,
}) {
  final isDelete = event == 'DELETE';
  switch (table) {
    case 'apartment_members':
      final mine = isDelete
          // Only the id is known: unknown membership id means "maybe me".
          ? (myMembershipId == null || oldRecord['id'] == myMembershipId)
          : newRecord['user_id'] == userId;
      return {
        SyncTopic.roommates,
        SyncTopic.invite,
        if (mine) SyncTopic.membership,
      };
    case 'apartment_activity':
      final action = newRecord['action'];
      return {
        SyncTopic.activity,
        SyncTopic.roommates,
        if (action == 'invite_sharing_changed' ||
            action == 'invite_regenerated' ||
            action == 'invite_revoked')
          SyncTopic.invite,
        if (_membershipActions.contains(action)) SyncTopic.membership,
      };
    case 'apartments':
      return {
        SyncTopic.apartment,
        SyncTopic.invite,
        if (isDelete) SyncTopic.membership,
      };
    case 'laundry_bookings':
      return {SyncTopic.laundry};
    case 'chores':
    case 'chore_assignees':
    case 'chore_completions':
      return {SyncTopic.chores};
    case 'chore_categories':
      return {SyncTopic.choreCategories, SyncTopic.chores};
    case 'apartment_updates':
      return {SyncTopic.updates};
    case 'expenses':
    case 'expense_shares':
    case 'expense_payments':
      return {SyncTopic.expenses};
    case 'poll_categories':
      return {SyncTopic.pollCategories};
    case 'notification_preferences':
      return {SyncTopic.notificationPrefs};
    case 'user_settings':
      return {SyncTopic.readReceiptsSetting};
    default:
      return const {};
  }
}

/// Collects topics from a burst of events (several rows often change in one
/// transaction) and flushes them once, after [delay] of quiet. Duplicate and
/// out-of-order events collapse into one reload of the confirmed state.
class SyncBatcher {
  SyncBatcher(this._flush, {this.delay = const Duration(milliseconds: 350)});

  final void Function(Set<SyncTopic> topics) _flush;
  final Duration delay;
  final Set<SyncTopic> _pending = {};
  Timer? _timer;
  bool _closed = false;

  void add(Iterable<SyncTopic> topics) {
    if (_closed || topics.isEmpty) return;
    _pending.addAll(topics);
    _timer?.cancel();
    _timer = Timer(delay, flushNow);
  }

  void flushNow() {
    _timer?.cancel();
    _timer = null;
    if (_closed || _pending.isEmpty) return;
    final topics = Set<SyncTopic>.of(_pending);
    _pending.clear();
    _flush(topics);
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    _pending.clear();
  }
}

/// Exponential backoff with jitter for re-subscribing a Realtime channel:
/// 1 s, 2 s, 4 s … up to [max], reset once the channel is joined again.
class ReconnectBackoff {
  ReconnectBackoff({
    this.base = const Duration(seconds: 1),
    this.max = const Duration(seconds: 30),
    math.Random? random,
  }) : _random = random ?? math.Random();

  final Duration base;
  final Duration max;
  final math.Random _random;
  int _attempt = 0;

  int get attempt => _attempt;

  Duration next() {
    final exp = base.inMilliseconds * math.pow(2, _attempt).toInt();
    _attempt = math.min(_attempt + 1, 16);
    final capped = math.min(exp, max.inMilliseconds);
    // ±20 % jitter so phones do not reconnect in lockstep.
    final jitter = (capped * 0.2 * (_random.nextDouble() * 2 - 1)).round();
    return Duration(milliseconds: math.max(0, capped + jitter));
  }

  void reset() => _attempt = 0;
}

/// Lets through at most one call per [window] (several triggers, such as
/// resume and network-back, often fire together).
class Throttle {
  Throttle(this.window, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final Duration window;
  final DateTime Function() _clock;
  DateTime? _last;

  bool allow() {
    final now = _clock();
    final last = _last;
    if (last != null && now.difference(last) < window) return false;
    _last = now;
    return true;
  }
}

/// Whether a Realtime `system` message says the channel's database-change
/// subscription is live ("Subscribed to PostgreSQL"). The `subscribed`
/// status comes earlier; changes made in between are not delivered, so
/// catching up must wait for this.
bool isPostgresReady(Object? payload) {
  if (payload is! Map) return false;
  return payload['extension'] == 'postgres_changes' &&
      payload['status'] == 'ok';
}
