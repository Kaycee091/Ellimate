import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/utils/date_time_utils.dart';
import '../../../shared/models/laundry_booking.dart';

const laundryHistoryPageSize = 30;

/// A booking row with its booker's profile joined in (`profiles`).
LaundryBooking laundryBookingFromRow(Map<String, dynamic> row) {
  final booking = LaundryBooking.fromJson(row);
  final profileData = row['profiles'];
  if (profileData is Map) {
    return booking.copyWith(
      userName: profileData['name'] as String?,
      userAvatarUrl: profileData['avatar_url'] as String?,
    );
  }
  return booking;
}

/// A page of [LaundryRepository.fetchHistoryPage].
class LaundryHistoryPage {
  const LaundryHistoryPage({
    required this.bookings,
    required this.hasMore,
    required this.serverNow,
    this.nextEndAt,
  });

  final List<LaundryBooking> bookings;
  final bool hasMore;

  /// The server's clock when the page was read.
  final DateTime serverNow;

  /// When the next booking of the apartment ends (it then joins history).
  final DateTime? nextEndAt;

  factory LaundryHistoryPage.fromJson(Map<String, dynamic> json,
      LaundryBooking Function(Map<String, dynamic>) parse, int limit) {
    final rows = (json['rows'] as List? ?? const [])
        .map((r) => parse(Map<String, dynamic>.from(r as Map)))
        .toList();
    return LaundryHistoryPage(
      bookings: rows,
      hasMore: rows.length >= limit,
      serverNow: DateTime.parse(json['server_now'] as String),
      nextEndAt: json['next_end_at'] == null
          ? null
          : DateTime.parse(json['next_end_at'] as String),
    );
  }

  /// How long until the history must be reloaded because a booking ended,
  /// measured on the server's clock (never the phone's date), plus a
  /// small margin. Null when nothing is scheduled.
  Duration? get refreshIn {
    final next = nextEndAt;
    if (next == null) return null;
    final d = next.difference(serverNow) + const Duration(seconds: 2);
    return d.isNegative ? const Duration(seconds: 2) : d;
  }
}

class LaundryRepository {
  LaundryRepository(this._supabase);

  final SupabaseClient _supabase;

  /// Active (not cancelled) bookings for [date], or from today onwards when
  /// [date] is null.
  Future<List<LaundryBooking>> fetchBookings({
    required String apartmentId,
    DateTime? date,
  }) async {
    try {
      var query = _supabase
          .from('laundry_bookings')
          .select('*, profiles(id, name, avatar_url)')
          .eq('apartment_id', apartmentId);

      if (date != null) {
        query = query.eq('booking_date', DateTimeUtils.formatBookingDate(date));
      } else {
        query = query.gte(
          'booking_date',
          DateTimeUtils.formatBookingDate(DateTime.now()),
        );
      }

      final data = await query
          .neq('status', 'cancelled')
          .order('booking_date', ascending: true)
          .order('start_time', ascending: true);

      return (data as List)
          .map((b) => laundryBookingFromRow(b as Map<String, dynamic>))
          .toList();
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to load laundry schedule.',
        originalError: e,
      );
    }
  }

  /// One page of booking history: bookings whose slot has ENDED, newest
  /// first (migration 019, public.laundry_history). "Ended" is decided on
  /// the server, from each booking's own date, end time and stored time
  /// zone, so a phone with a wrong clock or zone cannot change it. Row-level
  /// security applies (a member who joined later gets nothing older than
  /// their membership, migration 014). Statuses are returned as stored.
  /// Pass the last row of the previous page as [after] for the next page.
  Future<LaundryHistoryPage> fetchHistoryPage({
    required String apartmentId,
    LaundryBooking? after,
    int limit = laundryHistoryPageSize,
  }) async {
    try {
      final data = await _supabase.rpc('laundry_history', params: {
        'p_apartment_id': apartmentId,
        'p_before_end': after?.endedAt?.toUtc().toIso8601String(),
        'p_before_id': after?.id,
        'p_limit': limit,
      });
      return LaundryHistoryPage.fromJson(
          Map<String, dynamic>.from(data as Map), laundryBookingFromRow, limit);
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to load laundry history.',
        originalError: e,
      );
    }
  }

  Future<List<String>> fetchBookedSlots({
    required String apartmentId,
    required DateTime date,
  }) async {
    try {
      final data = await _supabase
          .from('laundry_bookings')
          .select('start_time')
          .eq('apartment_id', apartmentId)
          .eq('booking_date', DateTimeUtils.formatBookingDate(date))
          .neq('status', 'cancelled');

      return (data as List).map((b) => b['start_time'] as String).toList();
    } catch (e) {
      return [];
    }
  }

  Future<LaundryBooking> createBooking({
    required String apartmentId,
    required String userId,
    required DateTime bookingDate,
    required String startTime,
    required String endTime,
  }) async {
    try {
      // Atomic booking; overlaps are rejected by a database constraint.
      final data = await _supabase.rpc('book_laundry_slot_v2', params: {
        'p_apartment_id': apartmentId,
        'p_user_id': userId,
        'p_booking_date': DateTimeUtils.formatBookingDate(bookingDate),
        'p_start_time': startTime,
        'p_end_time': endTime,
        'p_tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
      });

      if (data == null) {
        throw const ConflictException(
          message: 'This laundry slot is no longer available.',
        );
      }

      return LaundryBooking.fromJson(Map<String, dynamic>.from(data as Map));
    } on AppException {
      rethrow;
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('slot_taken') ||
          msg.contains('exclusion') ||
          msg.contains('duplicate')) {
        throw const ConflictException(
          message: 'This laundry slot is no longer available.',
        );
      }
      if (msg.contains('invalid_booking_date')) {
        throw const ValidationException(
          message: 'That time slot has already passed. Please pick another.',
        );
      }
      if (msg.contains('booking_too_far_ahead')) {
        throw const ValidationException(
          message: 'You can book up to 60 days ahead.',
        );
      }
      if (msg.contains('not_member')) {
        throw const AppAuthException(
          message: 'You are no longer a member of this apartment.',
        );
      }
      if (msg.contains('socket') || msg.contains('failed host lookup')) {
        throw const NetworkException();
      }
      throw DatabaseException(
        message: 'Unable to book laundry slot. Please try again.',
        originalError: e,
      );
    }
  }

  /// Cancels one of the current user's own upcoming/current bookings.
  Future<void> cancelBooking(String bookingId) async {
    try {
      await _supabase.rpc('cancel_laundry_booking', params: {
        'p_booking_id': bookingId,
      });
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('booking_not_found_or_cannot_cancel')) {
        throw const NotFoundException(
          message: 'This booking can no longer be cancelled.',
        );
      }
      throw DatabaseException(
        message: 'Unable to cancel booking.',
        originalError: e,
      );
    }
  }

  Future<LaundryBooking?> fetchCurrentBooking(String apartmentId) async {
    try {
      final now = DateTime.now();
      final timeStr =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:00';

      final data = await _supabase
          .from('laundry_bookings')
          .select('*, profiles(id, name, avatar_url)')
          .eq('apartment_id', apartmentId)
          .eq('booking_date', DateTimeUtils.formatBookingDate(now))
          .lte('start_time', timeStr)
          .gt('end_time', timeStr)
          .inFilter('status', ['upcoming', 'current'])
          .limit(1)
          .maybeSingle();

      if (data == null) return null;
      return laundryBookingFromRow(data);
    } catch (e) {
      return null;
    }
  }
}
