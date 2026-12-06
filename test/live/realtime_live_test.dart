// Live checks against the real Supabase project. They run only when
// E2E_EMAIL and E2E_PASSWORD are set in the environment (never stored in
// files), and read the public URL and anon key from the untracked
// .env.json. They change nothing anyone else can see:
//   * Realtime: no-op updates of the signed-in user's OWN rows
//     (a notification's read flag set to its current value, own settings).
//   * Joining: only calls that the server refuses before writing anything.
//   * Voice notes: one temporary file in the user's own folder, removed at
//     the end; no chat message is posted, nobody is notified.
@Tags(['live'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import 'package:ellimate/core/services/sync_logic.dart';
import 'package:ellimate/features/laundry/data/laundry_repository.dart';
import 'package:ellimate/shared/models/laundry_booking.dart';

Future<LaundryHistoryPage> repoHistory(SupabaseClient db, String apartmentId) =>
    LaundryRepository(db).fetchHistoryPage(apartmentId: apartmentId);

void main() {
  final email = Platform.environment['E2E_EMAIL'];
  final password = Platform.environment['E2E_PASSWORD'];
  final envFile = File('.env.json');
  final skip = (email == null || password == null || !envFile.existsSync())
      ? 'Set E2E_EMAIL / E2E_PASSWORD to run live checks'
      : null;
  if (skip != null) {
    test('live checks', () {}, skip: skip);
    return;
  }

  late SupabaseClient db;
  late String userId;
  String? apartmentId;

  setUpAll(() async {
    if (skip != null) return;
    final env = jsonDecode(envFile.readAsStringSync()) as Map<String, dynamic>;
    db = SupabaseClient(
      env['SUPABASE_URL'] as String,
      env['SUPABASE_ANON_KEY'] as String,
    );
    final res =
        await db.auth.signInWithPassword(email: email!, password: password!);
    userId = res.user!.id;
    final m = await db
        .from('apartment_members')
        .select('apartment_id')
        .eq('user_id', userId)
        .maybeSingle();
    apartmentId = m?['apartment_id'] as String?;
  });

  tearDownAll(() async {
    if (skip != null) return;
    await db.removeAllChannels();
    await db.auth.signOut();
    await db.dispose();
  });

  /// Subscribes, waits until joined, runs [change], and returns the first
  /// event (or null after [timeout]).
  Future<PostgresChangePayload?> eventAfter({
    required String table,
    required PostgresChangeFilter filter,
    required Future<void> Function() change,
    PostgresChangeEvent event = PostgresChangeEvent.update,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final got = Completer<PostgresChangePayload>();
    final joined = Completer<void>();
    final ch = db
        .channel('live-test:$table:${DateTime.now().microsecondsSinceEpoch}')
        .onPostgresChanges(
          event: event,
          schema: 'public',
          table: table,
          filter: filter,
          callback: (p) {
            if (!got.isCompleted) got.complete(p);
          },
        )
        // Same readiness signal the app waits for (realtime_sync.dart).
        .onSystemEvents((payload) {
      if (isPostgresReady(payload) && !joined.isCompleted) joined.complete();
    }).subscribe();
    try {
      await joined.future.timeout(const Duration(seconds: 15));
      await change();
      return await got.future.timeout(timeout);
    } on TimeoutException {
      return null;
    } finally {
      await db.removeChannel(ch);
    }
  }

  group('Realtime (live)', () {
    test('notifications: read state reaches the other devices', () async {
      final n = await db
          .from('notifications')
          .select('id, is_read')
          .eq('user_id', userId)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      if (n == null) {
        markTestSkipped('This account has no notifications');
        return;
      }
      final id = n['id'] as String;
      final p = await eventAfter(
        table: 'notifications',
        filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq, column: 'user_id', value: userId),
        // Same value: nothing changes for the user.
        change: () => db
            .from('notifications')
            .update({'is_read': n['is_read']}).eq('id', id),
      );
      expect(p, isNotNull, reason: 'no Realtime event within 15 s');
      expect(p!.newRecord['id'], id);
      expect(p.newRecord['user_id'], userId);
    });

    test('notification settings changed on another device arrive (migration 013)',
        () async {
      final row = await db
          .from('notification_preferences')
          .select()
          .eq('user_id', userId)
          .maybeSingle();
      if (row == null) {
        markTestSkipped('No notification preferences row');
        return;
      }
      final p = await eventAfter(
        table: 'notification_preferences',
        filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq, column: 'user_id', value: userId),
        change: () => db
            .from('notification_preferences')
            .update({'updated_at': row['updated_at']}).eq('user_id', userId),
      );
      expect(p, isNotNull,
          reason: 'notification_preferences is not in the Realtime '
              'publication: apply migration 013');
    });

    test('read-receipt privacy changed on another device arrives (migration 013)',
        () async {
      final row = await db
          .from('user_settings')
          .select('read_receipts')
          .eq('user_id', userId)
          .maybeSingle();
      // The app's own call (no direct table writes), with the current value.
      final current = (row?['read_receipts'] as bool?) ?? true;
      final p = await eventAfter(
        table: 'user_settings',
        event: PostgresChangeEvent.all,
        filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq, column: 'user_id', value: userId),
        change: () =>
            db.rpc('set_read_receipts', params: {'p_enabled': current}),
      );
      expect(p, isNotNull,
          reason: 'user_settings is not in the Realtime publication: '
              'apply migration 013');
    });

    test('another apartment\'s channel gets nothing (filter + RLS)', () async {
      final otherApartment = const Uuid().v4();
      final p = await eventAfter(
        table: 'notifications',
        filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: otherApartment),
        change: () async {
          final n = await db
              .from('notifications')
              .select('id, is_read')
              .eq('user_id', userId)
              .limit(1)
              .maybeSingle();
          if (n != null) {
            await db
                .from('notifications')
                .update({'is_read': n['is_read']}).eq('id', n['id']);
          }
        },
        timeout: const Duration(seconds: 6),
      );
      expect(p, isNull);
    });
  });

  group('Joining (live, refused before any write)', () {
    test('an invalid or revoked code is rejected', () async {
      await expectLater(
        db.rpc('preview_invite', params: {'p_invite_code': 'ZZZZ0000'}),
        throwsA(isA<PostgrestException>().having(
            (e) => e.message, 'message', contains('invalid_invite_code'))),
      );
      await expectLater(
        db.rpc('join_apartment_by_code',
            params: {'p_invite_code': 'ZZZZ0000', 'p_user_id': userId}),
        throwsA(isA<PostgrestException>().having(
            (e) => e.message, 'message', contains('invalid_invite_code'))),
      );
    });

    test('joining for someone else is refused', () async {
      await expectLater(
        db.rpc('join_apartment_by_code', params: {
          'p_invite_code': 'ZZZZ0000',
          'p_user_id': const Uuid().v4(),
        }),
        throwsA(isA<PostgrestException>()
            .having((e) => e.message, 'message', contains('unauthorized'))),
      );
    });

    test('own apartment again: "already member" (the app treats it as joined)',
        () async {
      if (apartmentId == null) {
        markTestSkipped('Account is not in an apartment');
        return;
      }
      final info = await db
          .rpc('get_invite_info', params: {'p_apartment_id': apartmentId});
      final code = (info as Map)['code'] as String?;
      if (code == null) {
        markTestSkipped('Invitation code hidden or revoked for this account');
        return;
      }
      await expectLater(
        db.rpc('join_apartment_by_code',
            params: {'p_invite_code': code, 'p_user_id': userId}),
        throwsA(isA<PostgrestException>()
            .having((e) => e.message, 'message', contains('already_member'))),
      );
      final count = await db
          .from('apartment_members')
          .select('id')
          .eq('user_id', userId);
      expect((count as List).length, 1, reason: 'no second membership');
    });
  });

  group('History since joining (live, read-only, migration 014)', () {
    Future<DateTime?> historyFrom() async {
      final m = await db
          .from('apartment_members')
          .select('history_from')
          .eq('user_id', userId)
          .eq('apartment_id', apartmentId!)
          .single();
      final raw = m['history_from'] as String?;
      // '-infinity' (members from before 009): everything is visible.
      if (raw == null || raw.contains('infinity')) return null;
      return DateTime.parse(raw);
    }

    test('laundry history (019): only ended slots, newest first, statuses as stored',
        () async {
      if (apartmentId == null) {
        markTestSkipped('Account is not in an apartment');
        return;
      }
      final repo = LaundryRepository(db);
      final from = await historyFrom();
      final all = <LaundryBooking>[];
      LaundryHistoryPage page =
          await repo.fetchHistoryPage(apartmentId: apartmentId!, limit: 2);
      all.addAll(page.bookings);
      while (page.hasMore && all.length < 400) {
        page = await repo.fetchHistoryPage(
            apartmentId: apartmentId!, after: all.last, limit: 2);
        all.addAll(page.bookings);
      }
      expect(all.map((b) => b.id).toSet().length, all.length, reason: 'pages repeat rows');
      DateTime? prev;
      for (final b in all) {
        // Ended on the server clock, using the booking's own zone and end time.
        final offset = Duration(minutes: b.tzOffsetMinutes!);
        final localEnd = DateTime.utc(b.bookingDate.year, b.bookingDate.month,
                b.bookingDate.day)
            .add(Duration(
                hours: int.parse(b.endTime.substring(0, 2)),
                minutes: int.parse(b.endTime.substring(3, 5))));
        expect(b.endedAt!.toUtc(), localEnd.subtract(offset));
        expect(b.endedAt!.isAfter(page.serverNow), isFalse, reason: 'not ended yet');
        if (prev != null) expect(b.endedAt!.isAfter(prev), isFalse, reason: 'newest first');
        prev = b.endedAt;
        if (from != null) {
          final fromDay = DateTime.utc(from.toUtc().year, from.toUtc().month, from.toUtc().day);
          expect(!b.createdAt.isBefore(from) || !b.bookingDate.isBefore(fromDay), isTrue,
              reason: 'a booking from before this member joined is visible');
        }
      }
      // The function returns exactly what the table holds (nothing rewritten).
      if (all.isNotEmpty) {
        final raw = await db
            .from('laundry_bookings')
            .select('id, status, updated_at')
            .inFilter('id', all.take(50).map((b) => b.id).toList()) as List;
        final byId = {for (final r in raw.cast<Map<String, dynamic>>()) r['id']: r};
        for (final b in all.take(50)) {
          expect(byId[b.id]?['status'], b.status.value);
        }
      }
      if (page.nextEndAt != null) {
        expect(page.nextEndAt!.isAfter(page.serverNow), isTrue);
      }
      // ignore: avoid_print
      print('laundry history rows visible: ${all.length}');
    });

    test('laundry history of another apartment is empty, signed out is refused',
        () async {
      final other = await repoHistory(db, const Uuid().v4());
      expect(other.bookings, isEmpty);
      expect(other.nextEndAt, isNull);
      final env = jsonDecode(envFile.readAsStringSync()) as Map<String, dynamic>;
      final anon = SupabaseClient(env['SUPABASE_URL'] as String, env['SUPABASE_ANON_KEY'] as String);
      addTearDown(anon.dispose);
      await expectLater(
          anon.rpc('laundry_history', params: {'p_apartment_id': apartmentId ?? const Uuid().v4()}),
          throwsA(isA<PostgrestException>()));
    });

    test('meetings visible to this member follow the rule', () async {
      if (apartmentId == null) {
        markTestSkipped('Account is not in an apartment');
        return;
      }
      final rows = await db
          .from('meetings')
          .select('id, status, created_at, ended_at')
          .eq('apartment_id', apartmentId!) as List;
      final from = await historyFrom();
      if (from != null) {
        for (final r in rows.cast<Map<String, dynamic>>()) {
          final created = DateTime.parse(r['created_at'] as String);
          final ended = r['ended_at'] == null
              ? null
              : DateTime.parse(r['ended_at'] as String);
          final ok = !created.isBefore(from) ||
              ['scheduled', 'live'].contains(r['status']) ||
              (ended != null && !ended.isBefore(from));
          expect(ok, isTrue, reason: 'meeting from before joining visible');
        }
      }
      // Attendance lists load with their meetings.
      if (rows.isNotEmpty) {
        await db
            .from('meeting_participants')
            .select('meeting_id')
            .eq('meeting_id', (rows.first as Map)['id'] as String);
      }
      // ignore: avoid_print
      print('meetings visible: ${rows.length} '
          '(history_from: ${from == null ? 'all' : 'set'})');
    });
  });

  group('Platform admin dashboard is closed to ordinary accounts (live, 017)',
      () {
    test('an apartment admin is not a platform admin and sees nothing', () async {
      final who = await db.rpc('admin_whoami') as Map;
      expect(who['is_platform_admin'], isFalse);
      expect(who.containsKey('email'), isFalse, reason: 'no data for non-admins');
      for (final call in <Future<dynamic> Function()>[
        () => db.rpc('admin_overview'),
        () => db.rpc('admin_list_users', params: {'p_limit': 5}),
        () => db.rpc('admin_list_apartments'),
        () => db.rpc('admin_activity'),
        () => db.rpc('admin_audit_log'),
        () => db.rpc('admin_get_user', params: {'p_user_id': userId}),
        // Refused before anything happens (and never on a real account).
        () => db.rpc('admin_set_account_status', params: {
              'p_user_id': const Uuid().v4(),
              'p_status': 'suspended',
              'p_reason': 'live test',
            }),
      ]) {
        await expectLater(call(),
            throwsA(isA<PostgrestException>().having((e) => e.message, 'message', contains('forbidden'))));
      }
    });

    test('the platform schema is not reachable through the API', () async {
      await expectLater(
        db.schema('platform').from('admins').select(),
        throwsA(isA<PostgrestException>()),
      );
    });

    test('signed out: admin functions cannot even be called', () async {
      final env = jsonDecode(envFile.readAsStringSync()) as Map<String, dynamic>;
      final anon = SupabaseClient(env['SUPABASE_URL'] as String, env['SUPABASE_ANON_KEY'] as String);
      addTearDown(anon.dispose);
      await expectLater(anon.rpc('admin_overview'), throwsA(isA<PostgrestException>()));
      await expectLater(anon.rpc('admin_whoami'), throwsA(isA<PostgrestException>()));
    });

    test('the suspension check lets active accounts through', () async {
      // Every request passes the pre-request check; a normal read works.
      final rows = await db.from('profiles').select('id').eq('id', userId);
      expect((rows as List).length, 1);
    });
  });

  // Read-only and refused calls only: no support request is created.
  group('Support requests (live, 018)', () {
    test('a member can list their own requests, without admin notes', () async {
      final list = await db.rpc('my_support_requests', params: {'p_limit': 5}) as List;
      for (final r in list.cast<Map>()) {
        expect(r.containsKey('admin_note'), isFalse);
      }
    });

    test('invalid input is refused on the server before anything is stored', () async {
      await expectLater(
        db.rpc('submit_support_request', params: {
          'p_category': 'not-a-category',
          'p_subject': 'Live test',
          'p_message': 'Refused before insert.',
        }),
        throwsA(isA<PostgrestException>().having((e) => e.message, 'message', contains('invalid_category'))),
      );
    });

    test('an apartment admin cannot read or change the support inbox', () async {
      await expectLater(db.rpc('admin_list_support_requests'),
          throwsA(isA<PostgrestException>().having((e) => e.message, 'message', contains('forbidden'))));
      await expectLater(
          db.rpc('admin_update_support_request',
              params: {'p_id': const Uuid().v4(), 'p_status': 'closed'}),
          throwsA(isA<PostgrestException>().having((e) => e.message, 'message', contains('forbidden'))));
      await expectLater(db.schema('platform').from('support_requests').select(),
          throwsA(isA<PostgrestException>()));
    });

    test('signed out: support functions cannot be called', () async {
      final env = jsonDecode(envFile.readAsStringSync()) as Map<String, dynamic>;
      final anon = SupabaseClient(env['SUPABASE_URL'] as String, env['SUPABASE_ANON_KEY'] as String);
      addTearDown(anon.dispose);
      await expectLater(anon.rpc('my_support_requests'), throwsA(isA<PostgrestException>()));
      await expectLater(
          anon.rpc('submit_support_request', params: {
            'p_category': 'other',
            'p_subject': 'Anon',
            'p_message': 'Should be refused.',
          }),
          throwsA(isA<PostgrestException>()));
    });
  });

  group('Voice note storage (live)', () {
    test('upload is idempotent, readable by the owner, removed after', () async {
      if (apartmentId == null) {
        markTestSkipped('Account is not in an apartment');
        return;
      }
      final bucket = db.storage.from('voice-notes');
      final path = '$apartmentId/$userId/${const Uuid().v4()}.m4a';
      final bytes = Uint8List.fromList(List.generate(2048, (i) => i % 251));
      try {
        await bucket.uploadBinary(path, bytes,
            fileOptions:
                const FileOptions(contentType: 'audio/mp4', upsert: false));
        // A retry of the same message: refused as a duplicate, no 2nd copy.
        Object? dup;
        try {
          await bucket.uploadBinary(path, bytes,
              fileOptions:
                  const FileOptions(contentType: 'audio/mp4', upsert: false));
        } catch (e) {
          dup = e;
        }
        expect(dup, isA<StorageException>());
        final s = dup as StorageException;
        expect(
            s.statusCode == '409' ||
                s.message.toLowerCase().contains('exists') ||
                s.message.toLowerCase().contains('duplicate'),
            isTrue,
            reason: '${s.statusCode}');

        final down = await bucket.download(path);
        expect(down, bytes);
      } finally {
        await bucket.remove([path]);
      }
    });

    test('not readable without signing in', () async {
      if (apartmentId == null) {
        markTestSkipped('Account is not in an apartment');
        return;
      }
      final env = jsonDecode(envFile.readAsStringSync()) as Map<String, dynamic>;
      final anon = SupabaseClient(
        env['SUPABASE_URL'] as String,
        env['SUPABASE_ANON_KEY'] as String,
      );
      addTearDown(anon.dispose);
      final list = await anon.storage
          .from('voice-notes')
          .list(path: '$apartmentId/$userId');
      expect(list, isEmpty);
      await expectLater(
        anon.storage
            .from('voice-notes')
            .download('$apartmentId/$userId/does-not-matter.m4a'),
        throwsA(anything),
      );
    });
  });
}
