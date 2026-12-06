import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/laundry_booking.dart';
import '../../../shared/widgets/back_navigation.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_states.dart';

/// What the history screen shows: bookings whose slot has ended, newest
/// first, loaded page by page.
class LaundryHistoryState {
  const LaundryHistoryState({
    required this.bookings,
    required this.hasMore,
    this.loadingMore = false,
    this.loadMoreFailed = false,
  });

  final List<LaundryBooking> bookings;
  final bool hasMore;
  final bool loadingMore;
  final bool loadMoreFailed;

  LaundryHistoryState copyWith({
    List<LaundryBooking>? bookings,
    bool? hasMore,
    bool? loadingMore,
    bool? loadMoreFailed,
  }) =>
      LaundryHistoryState(
        bookings: bookings ?? this.bookings,
        hasMore: hasMore ?? this.hasMore,
        loadingMore: loadingMore ?? this.loadingMore,
        loadMoreFailed: loadMoreFailed ?? this.loadMoreFailed,
      );
}

/// Ended laundry bookings (migration 019; the server decides what has
/// ended). Reloaded by the apartment Realtime channel, when the app comes
/// back to the foreground (core/services/realtime_sync), and at the exact
/// moment the next booking ends.
final laundryHistoryProvider = AsyncNotifierProvider.autoDispose<
    LaundryHistoryNotifier, LaundryHistoryState>(LaundryHistoryNotifier.new);

class LaundryHistoryNotifier
    extends AutoDisposeAsyncNotifier<LaundryHistoryState> {
  String? _apartmentId;

  @override
  Future<LaundryHistoryState> build() async {
    final apartment = await ref.watch(currentApartmentProvider.future);
    if (apartment == null) {
      return const LaundryHistoryState(bookings: [], hasMore: false);
    }
    _apartmentId = apartment.id;
    final page = await ref
        .read(laundryRepositoryProvider)
        .fetchHistoryPage(apartmentId: apartment.id);

    // A booking that is still running joins history when it ends.
    final wait = page.refreshIn;
    if (wait != null && wait < const Duration(days: 2)) {
      final timer = Timer(wait, ref.invalidateSelf);
      ref.onDispose(timer.cancel);
    }
    return LaundryHistoryState(bookings: page.bookings, hasMore: page.hasMore);
  }

  /// Appends the next page.
  Future<void> loadMore() async {
    final current = state.valueOrNull;
    final apartmentId = _apartmentId;
    if (current == null ||
        apartmentId == null ||
        !current.hasMore ||
        current.loadingMore ||
        current.bookings.isEmpty) {
      return;
    }
    state = AsyncData(current.copyWith(loadingMore: true, loadMoreFailed: false));
    try {
      final page = await ref.read(laundryRepositoryProvider).fetchHistoryPage(
            apartmentId: apartmentId,
            after: current.bookings.last,
          );
      final seen = current.bookings.map((b) => b.id).toSet();
      state = AsyncData(LaundryHistoryState(
        bookings: [
          ...current.bookings,
          ...page.bookings.where((b) => !seen.contains(b.id)),
        ],
        hasMore: page.hasMore,
      ));
    } catch (_) {
      final latest = state.valueOrNull ?? current;
      state = AsyncData(latest.copyWith(loadingMore: false, loadMoreFailed: true));
    }
  }
}

/// Groups [bookings] (already newest first) by day, keeping the order.
List<MapEntry<DateTime, List<LaundryBooking>>> groupBookingsByDay(
    List<LaundryBooking> bookings) {
  final groups = <DateTime, List<LaundryBooking>>{};
  for (final b in bookings) {
    final d = b.bookingDate;
    groups.putIfAbsent(DateTime(d.year, d.month, d.day), () => []).add(b);
  }
  return groups.entries.toList();
}

/// The label shown on a past booking. ElliMate has no "laundry done"
/// check-in: the database marks a booking `completed` automatically when its
/// slot ends, so a past booking is shown as "Ended", never as "Completed".
/// Cancelled bookings stay "Cancelled".
String laundryHistoryLabel(BookingStatus stored) =>
    stored == BookingStatus.cancelled ? 'Cancelled' : 'Ended';

/// The status exactly as stored, in words (shown in the booking's details).
String storedStatusText(BookingStatus stored) => switch (stored) {
      BookingStatus.completed => 'Completed (set automatically when the slot ended)',
      BookingStatus.cancelled => 'Cancelled',
      BookingStatus.current => 'In progress (not yet updated)',
      BookingStatus.upcoming => 'Upcoming (not yet updated)',
    };

/// "UTC+01:00" for a stored offset in minutes.
String utcOffsetLabel(int minutes) {
  final sign = minutes < 0 ? '-' : '+';
  final m = minutes.abs();
  return 'UTC$sign${(m ~/ 60).toString().padLeft(2, '0')}:'
      '${(m % 60).toString().padLeft(2, '0')}';
}

class LaundryHistoryScreen extends ConsumerWidget {
  const LaundryHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyAsync = ref.watch(laundryHistoryProvider);
    final myId = ref.watch(currentUserIdProvider);

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded),
          tooltip: 'Back',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text('Booking history', style: AppTypography.sectionHeading),
      ),
      body: historyAsync.when(
        skipLoadingOnRefresh: true,
        skipLoadingOnReload: true,
        loading: () => const ElliMateLoading(),
        error: (e, _) => ElliMateErrorState(
          message: 'Unable to load laundry history.',
          onRetry: () => ref.invalidate(laundryHistoryProvider),
        ),
        data: (history) {
          final bookings = history.bookings;
          final days = groupBookingsByDay(bookings);
          return RefreshIndicator(
            color: AppColors.primaryCoral,
            onRefresh: () async => ref.invalidate(laundryHistoryProvider),
            child: bookings.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: const [
                      SizedBox(height: 80),
                      ElliMateEmptyState(
                        icon: Icons.history_rounded,
                        title: 'No past bookings yet',
                        subtitle: 'Bookings appear here once their time slot '
                            'has ended. Bookings from before you joined are '
                            'not shown.',
                      ),
                    ],
                  )
                : NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n.metrics.extentAfter < 400 &&
                          !history.loadMoreFailed) {
                        ref.read(laundryHistoryProvider.notifier).loadMore();
                      }
                      return false;
                    },
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                      itemCount: days.length + 1,
                      itemBuilder: (context, i) {
                        if (i == days.length) {
                          return _ListFooter(history: history);
                        }
                        final day = days[i];
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding:
                                  const EdgeInsets.only(top: 12, bottom: 8),
                              child: Text(
                                DateFormat('EEEE d MMM yyyy').format(day.key),
                                style: AppTypography.small
                                    .copyWith(color: AppColors.secondaryText),
                              ),
                            ),
                            for (final b in day.value)
                              _HistoryTile(
                                  booking: b, isMine: b.userId == myId),
                          ],
                        );
                      },
                    ),
                  ),
          );
        },
      ),
    );
  }
}

class _ListFooter extends ConsumerWidget {
  const _ListFooter({required this.history});
  final LaundryHistoryState history;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (history.loadingMore) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (history.hasMore) {
      return Center(
        child: TextButton(
          key: const ValueKey('laundry-history-more'),
          onPressed: () => ref.read(laundryHistoryProvider.notifier).loadMore(),
          child: Text(history.loadMoreFailed
              ? 'Could not load more. Try again'
              : 'Show older bookings'),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text('No older bookings',
            style: AppTypography.caption.copyWith(color: AppColors.secondaryText)),
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.booking, required this.isMine});
  final LaundryBooking booking;
  final bool isMine;

  @override
  Widget build(BuildContext context) {
    final cancelled = booking.status == BookingStatus.cancelled;
    final label = laundryHistoryLabel(booking.status);
    final (bg, fg) = cancelled
        ? (AppColors.error.withValues(alpha: 0.10), AppColors.error)
        : (AppColors.secondaryText.withValues(alpha: 0.10), AppColors.secondaryText);
    final name = isMine ? 'You' : (booking.userName ?? 'Former member');
    final time = '${booking.startTime.substring(0, 5)} – '
        '${booking.endTime.substring(0, 5)}';

    return Semantics(
      button: true,
      label: '$name, $time, $label',
      child: Material(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _showDetails(context, name),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.lightBorder),
            ),
            child: Row(
              children: [
                ElliMateAvatar(
                  imageUrl: booking.userAvatarUrl,
                  name: booking.userName ?? '?',
                  radius: 18,
                  userId: booking.userId,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: AppTypography.bodySemiBold,
                          overflow: TextOverflow.ellipsis),
                      Text(time,
                          style: AppTypography.small.copyWith(
                              color: AppColors.secondaryText,
                              decoration:
                                  cancelled ? TextDecoration.lineThrough : null)),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(label,
                      style: AppTypography.caption
                          .copyWith(color: fg, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
        ),
      ),
    ).withBottomGap();
  }

  void _showDetails(BuildContext context, String name) {
    final offset = booking.tzOffsetMinutes;
    final ended = booking.endedAt?.toLocal();
    final rows = <(String, String)>[
      ('Booked by', name),
      ('Date', DateFormat('EEEE d MMM yyyy').format(booking.bookingDate)),
      (
        'Time',
        '${booking.startTime.substring(0, 5)} – ${booking.endTime.substring(0, 5)}'
            '${offset == null ? '' : ' (${utcOffsetLabel(offset)})'}'
      ),
      if (ended != null)
        ('Slot ended', DateFormat('d MMM yyyy, HH:mm').format(ended)),
      ('Status on record', storedStatusText(booking.status)),
      if (booking.status == BookingStatus.cancelled)
        (
          'Cancelled on',
          DateFormat('d MMM yyyy, HH:mm').format(booking.updatedAt.toLocal())
        ),
      (
        'Booked on',
        DateFormat('d MMM yyyy, HH:mm').format(booking.createdAt.toLocal())
      ),
      ('Booking ID', booking.id.substring(0, 8).toUpperCase()),
    ];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Laundry booking', style: AppTypography.sectionHeading),
              const SizedBox(height: 12),
              for (final (k, v) in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 120,
                        child: Text(k,
                            style: AppTypography.small
                                .copyWith(color: AppColors.secondaryText)),
                      ),
                      Expanded(child: Text(v, style: AppTypography.small)),
                    ],
                  ),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: booking.id));
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copy booking ID'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

extension on Widget {
  Widget withBottomGap() =>
      Padding(padding: const EdgeInsets.only(bottom: 8), child: this);
}
