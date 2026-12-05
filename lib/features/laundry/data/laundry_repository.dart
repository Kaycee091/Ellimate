import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/utils/date_time_utils.dart';
import '../../../shared/models/laundry_booking.dart';

class LaundryRepository {
  LaundryRepository(this._supabase);

  final SupabaseClient _supabase;

  LaundryBooking _fromRow(Map<String, dynamic> row) {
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
          .map((b) => _fromRow(b as Map<String, dynamic>))
          .toList();
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to load laundry schedule.',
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
      return _fromRow(data);
    } catch (e) {
      return null;
    }
  }
}
