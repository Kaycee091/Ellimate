import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Why the app should catch up with the database.
enum SyncReason { resumed, networkBack }

/// Ticks whenever the app should reconcile with the database: it came back
/// from the background (phones suspend sockets there, so Realtime events
/// can be missed) or the network came back after being lost. Listen with
/// `ref.listen(syncPulseProvider, ...)`.
///
/// Opening the notification shade or a system dialog only makes the app
/// "inactive", which does not count: only a real trip to the background.
final syncPulseProvider =
    NotifierProvider<SyncPulse, ({int count, SyncReason? reason})>(
        SyncPulse.new);

/// Whether the device currently has a network (best effort; Realtime and
/// the API are the real test).
final isOnlineProvider = StateProvider<bool>((ref) => true);

class SyncPulse extends Notifier<({int count, SyncReason? reason})> {
  bool _wasHidden = false;
  bool _offline = false;

  @override
  ({int count, SyncReason? reason}) build() {
    AppLifecycleListener? life;
    try {
      life = AppLifecycleListener(
        onHide: () => _wasHidden = true,
        onPause: () => _wasHidden = true,
        onResume: () {
          if (!_wasHidden) return;
          _wasHidden = false;
          pulse(SyncReason.resumed);
        },
      );
    } catch (_) {
      // No widgets binding (unit tests).
    }

    StreamSubscription<List<ConnectivityResult>>? sub;
    try {
      sub = Connectivity().onConnectivityChanged.listen(
        (results) => _onConnectivity(results),
        onError: (_) {},
      );
    } catch (_) {
      // Plugin unavailable (tests, unsupported platform).
    }

    ref.onDispose(() {
      life?.dispose();
      sub?.cancel();
    });
    return (count: 0, reason: null);
  }

  void _onConnectivity(List<ConnectivityResult> results) {
    final offline =
        results.isEmpty || results.every((r) => r == ConnectivityResult.none);
    ref.read(isOnlineProvider.notifier).state = !offline;
    if (_offline && !offline) pulse(SyncReason.networkBack);
    _offline = offline;
  }

  /// Asks every listener to reconcile now.
  void pulse(SyncReason reason) {
    state = (count: state.count + 1, reason: reason);
  }

  @visibleForTesting
  void debugConnectivity(List<ConnectivityResult> results) =>
      _onConnectivity(results);
}
