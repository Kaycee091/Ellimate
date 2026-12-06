import 'dart:async';

import 'package:ellimate/core/services/providers.dart';
import 'package:ellimate/core/services/realtime_sync.dart';
import 'package:ellimate/core/services/sync_logic.dart';
import 'package:ellimate/features/auth/domain/auth_providers.dart';
import 'package:ellimate/features/laundry/data/laundry_repository.dart';
import 'package:ellimate/features/laundry/presentation/laundry_history_screen.dart';
import 'package:ellimate/shared/models/apartment.dart';
import 'package:ellimate/shared/models/laundry_booking.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A row as public.laundry_history returns it (migration 019).
Map<String, dynamic> _row(String id, String date, String start, String user,
    {String status = 'completed',
    String? name,
    int offset = 60,
    int minutes = 60}) {
  final s = int.parse(start.substring(0, 2));
  final endLocal = DateTime.parse('${date}T$start:00Z').add(Duration(minutes: minutes));
  final end = '${endLocal.hour.toString().padLeft(2, '0')}:${endLocal.minute.toString().padLeft(2, '0')}:00';
  return {
    'id': '$id-0000-4000-8000-000000000000',
    'apartment_id': 'apt',
    'user_id': user,
    'booking_date': date,
    'start_time': '${s.toString().padLeft(2, '0')}:00:00',
    'end_time': end,
    'status': status,
    'tz_offset_minutes': offset,
    'created_at': '${date}T05:00:00Z',
    'updated_at': '${date}T05:00:00Z',
    'ended_at': endLocal.subtract(Duration(minutes: offset)).toIso8601String(),
    'profiles': name == null ? null : {'id': user, 'name': name, 'avatar_url': null},
  };
}

LaundryHistoryPage _page(List<Map<String, dynamic>> rows,
        {int limit = laundryHistoryPageSize,
        String serverNow = '2026-12-06T12:00:00Z',
        String? nextEnd}) =>
    LaundryHistoryPage.fromJson({
      'rows': rows,
      'server_now': serverNow,
      'next_end_at': nextEnd,
    }, laundryBookingFromRow, limit);

class _FakeLaundry implements LaundryRepository {
  _FakeLaundry(this.pages);

  /// Pages returned in order: the first load, then each "load more".
  final List<FutureOr<LaundryHistoryPage> Function()> pages;
  final calls = <LaundryBooking?>[];
  int firstLoads = 0;

  @override
  Future<LaundryHistoryPage> fetchHistoryPage({
    required String apartmentId,
    LaundryBooking? after,
    int limit = laundryHistoryPageSize,
  }) async {
    calls.add(after);
    if (after == null) firstLoads++;
    final i = after == null ? 0 : calls.where((c) => c != null).length;
    return pages[i.clamp(0, pages.length - 1)]();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _apartment = Apartment(
  id: 'apt',
  name: 'Flat',
  createdBy: 'me',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

List<Override> _overrides(_FakeLaundry fake) => [
      currentUserIdProvider.overrideWithValue('me'),
      currentApartmentProvider.overrideWith((ref) async => _apartment),
      laundryRepositoryProvider.overrideWithValue(fake),
    ];

Widget _wrap(_FakeLaundry fake) => ProviderScope(
      overrides: _overrides(fake),
      child: const MaterialApp(home: LaundryHistoryScreen()),
    );

void main() {
  test('groupBookingsByDay keeps newest-first order and groups per day', () {
    final days = groupBookingsByDay([
      LaundryBooking.fromJson(_row('00000001', '2026-12-03', '18', 'a')),
      LaundryBooking.fromJson(_row('00000002', '2026-12-03', '09', 'b')),
      LaundryBooking.fromJson(_row('00000003', '2026-12-01', '10', 'a')),
    ]);
    expect(days.map((e) => e.key), [DateTime(2026, 12, 3), DateTime(2026, 12, 1)]);
    expect(days.first.value.map((b) => b.id.substring(0, 8)), ['00000001', '00000002']);
  });

  test('a past booking is never labelled "Completed"', () {
    expect(laundryHistoryLabel(BookingStatus.completed), 'Ended');
    expect(laundryHistoryLabel(BookingStatus.upcoming), 'Ended');
    expect(laundryHistoryLabel(BookingStatus.current), 'Ended');
    expect(laundryHistoryLabel(BookingStatus.cancelled), 'Cancelled');
    expect(storedStatusText(BookingStatus.completed), contains('automatically'));
    expect(storedStatusText(BookingStatus.upcoming), startsWith('Upcoming'));
    expect(utcOffsetLabel(60), 'UTC+01:00');
    expect(utcOffsetLabel(-330), 'UTC-05:30');
    expect(utcOffsetLabel(840), 'UTC+14:00');
  });

  test('the server row keeps its time zone, end instant and stored status', () {
    final b = LaundryBooking.fromJson(
        _row('00000009', '2026-12-02', '22', 'u', status: 'upcoming', offset: -300));
    expect(b.tzOffsetMinutes, -300);
    expect(b.status, BookingStatus.upcoming); // not rewritten
    // 22:00–23:00 at UTC-5 ends at 04:00 UTC the next day.
    expect(b.endedAt!.toUtc(), DateTime.utc(2026, 12, 3, 4));
  });

  test('the expiry refresh is timed on the server clock, not the phone', () {
    final p = _page([], serverNow: '2026-12-06T12:00:00Z', nextEnd: '2026-12-06T12:30:00Z');
    expect(p.refreshIn, const Duration(minutes: 30, seconds: 2));
    expect(_page([], nextEnd: null).refreshIn, isNull);
    // Already due (clock skew between calls): reload almost at once.
    expect(_page([], serverNow: '2026-12-06T12:00:05Z', nextEnd: '2026-12-06T12:00:00Z').refreshIn,
        const Duration(seconds: 2));
    expect(_page(List.generate(30, (i) => _row('${10000000 + i}', '2026-12-01', '10', 'u'))).hasMore, isTrue);
    expect(_page([_row('00000001', '2026-12-01', '10', 'u')]).hasMore, isFalse);
  });

  testWidgets('shows ended bookings by day with names, times and status',
      (tester) async {
    final fake = _FakeLaundry([
      () => _page([
            _row('00000001', '2026-12-03', '18', 'me', name: 'Kay'),
            _row('00000002', '2026-12-03', '09', 'r1', name: 'Ada', status: 'cancelled'),
            _row('00000003', '2026-12-01', '10', 'r2', status: 'upcoming'),
          ]),
    ]);
    await tester.pumpWidget(_wrap(fake));
    await tester.pumpAndSettle();
    expect(find.text('Booking history'), findsOneWidget);
    expect(find.text('Thursday 3 Dec 2026'), findsOneWidget);
    expect(find.text('Tuesday 1 Dec 2026'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
    expect(find.text('Ada'), findsOneWidget);
    expect(find.text('Former member'), findsOneWidget);
    expect(find.text('18:00 – 19:00'), findsOneWidget);
    expect(find.text('Cancelled'), findsOneWidget);
    expect(find.text('Ended'), findsNWidgets(2));
    expect(find.text('Completed'), findsNothing);
    expect(find.text('No older bookings'), findsOneWidget);

    // Details: original status, time zone and booking ID.
    await tester.tap(find.text('Former member'));
    await tester.pumpAndSettle();
    expect(find.text('Upcoming (not yet updated)'), findsOneWidget);
    expect(find.textContaining('UTC+01:00'), findsOneWidget);
    expect(find.text('00000003'), findsOneWidget);
  });

  testWidgets('empty history explains when bookings appear', (tester) async {
    await tester.pumpWidget(_wrap(_FakeLaundry([() => _page([])])));
    await tester.pumpAndSettle();
    expect(find.text('No past bookings yet'), findsOneWidget);
    expect(find.textContaining('time slot has ended'), findsOneWidget);
    expect(find.textContaining('before you joined'), findsOneWidget);
  });

  testWidgets('loading state, then a load error offers retry', (tester) async {
    final gate = Completer<LaundryHistoryPage>();
    var fail = true;
    final fake = _FakeLaundry([
      () async {
        if (!gate.isCompleted) return gate.future;
        if (fail) throw Exception('offline');
        return _page([_row('00000001', '2026-12-03', '18', 'me')]);
      },
    ]);
    await tester.pumpWidget(_wrap(fake));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    gate.completeError(Exception('offline'));
    await tester.pumpAndSettle();
    expect(find.text('Unable to load laundry history.'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('You'), findsOneWidget);
  });

  testWidgets('older pages load after the last row, without repeats',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final first = List.generate(
        laundryHistoryPageSize,
        (i) => _row('${10000000 + i}', '2026-11-${(30 - i ~/ 3).toString().padLeft(2, '0')}',
            '${(20 - i % 3)}', 'me'));
    final fake = _FakeLaundry([
      () => _page(first),
      () => _page([first.last, _row('99999999', '2026-10-01', '10', 'r1', name: 'Old')]),
    ]);
    await tester.pumpWidget(_wrap(fake));
    await tester.pumpAndSettle();
    // Scrolling near the end fetches the next page by itself.
    for (var i = 0; i < 4; i++) {
      await tester.drag(find.byType(Scrollable), const Offset(0, -3000));
      await tester.pumpAndSettle();
    }
    expect(fake.calls.whereType<LaundryBooking>().single.id, first.last['id']); // cursor = last row
    expect(find.text('Old'), findsOneWidget);
    expect(find.text('No older bookings'), findsOneWidget);
  });

  testWidgets('history reloads when the next booking ends', (tester) async {
    // The phone clock is irrelevant: the wait comes from the server's times.
    final fake = _FakeLaundry([
      () => _page([], serverNow: '2026-12-06T12:00:00Z', nextEnd: '2026-12-06T12:10:00Z'),
    ]);
    await tester.pumpWidget(_wrap(fake));
    await tester.pumpAndSettle();
    expect(fake.firstLoads, 1);
    await tester.pump(const Duration(minutes: 9));
    expect(fake.firstLoads, 1);
    await tester.pump(const Duration(minutes: 1, seconds: 3));
    await tester.pumpAndSettle();
    expect(fake.firstLoads, 2);
  });

  test('a laundry change from Realtime (or coming back) reloads the history',
      () async {
    final fake = _FakeLaundry([() => _page([])]);
    final container = ProviderContainer(overrides: _overrides(fake));
    addTearDown(container.dispose);
    final sub = container.listen(laundryHistoryProvider, (_, __) {});
    addTearDown(sub.close);
    await container.read(laundryHistoryProvider.future);
    expect(fake.firstLoads, 1);

    final probe = Provider<void>((ref) {
      applySyncTopics(ref, {SyncTopic.laundry});
    });
    container.read(probe);
    await container.read(laundryHistoryProvider.future);
    expect(fake.firstLoads, 2);
  });

  test('switching apartments clears the history', () async {
    final fake = _FakeLaundry([() => _page([])]);
    final container = ProviderContainer(overrides: _overrides(fake));
    addTearDown(container.dispose);
    final sub = container.listen(laundryHistoryProvider, (_, __) {});
    addTearDown(sub.close);
    await container.read(laundryHistoryProvider.future);
    invalidateApartmentScoped(container.invalidate);
    await container.read(laundryHistoryProvider.future);
    expect(fake.firstLoads, 2);
  });
}
