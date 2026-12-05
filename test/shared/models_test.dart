import 'package:ellimate/shared/models/apartment.dart';
import 'package:ellimate/shared/models/laundry_booking.dart';
import 'package:ellimate/shared/models/notification_preference.dart';
import 'package:flutter_test/flutter_test.dart';

LaundryBooking _booking({
  String date = '2026-12-02',
  String start = '10:00:00',
  String end = '11:00:00',
  String status = 'upcoming',
}) {
  return LaundryBooking.fromJson({
    'id': 'b1',
    'apartment_id': 'a1',
    'user_id': 'u1',
    'booking_date': date,
    'start_time': start,
    'end_time': end,
    'status': status,
    'created_at': '2026-12-01T08:00:00Z',
    'updated_at': null,
  });
}

void main() {
  group('LaundryBooking.effectiveStatus', () {
    test('is upcoming before the slot starts', () {
      expect(_booking().effectiveStatus(DateTime(2026, 12, 2, 9, 59)),
          BookingStatus.upcoming);
    });

    test('is current during the slot', () {
      expect(_booking().effectiveStatus(DateTime(2026, 12, 2, 10, 0)),
          BookingStatus.current);
      expect(_booking().effectiveStatus(DateTime(2026, 12, 2, 10, 59)),
          BookingStatus.current);
    });

    test('is completed once the slot has ended', () {
      expect(_booking().effectiveStatus(DateTime(2026, 12, 2, 11, 0)),
          BookingStatus.completed);
    });

    test('stays cancelled regardless of time', () {
      expect(
        _booking(status: 'cancelled')
            .effectiveStatus(DateTime(2026, 12, 2, 10, 30)),
        BookingStatus.cancelled,
      );
    });

    test('start/end use the booking date', () {
      final b = _booking();
      expect(b.startDateTime, DateTime(2026, 12, 2, 10));
      expect(b.endDateTime, DateTime(2026, 12, 2, 11));
    });
  });

  test('Apartment.fromJson tolerates a null created_by', () {
    final apt = Apartment.fromJson({
      'id': 'a1',
      'name': 'Flat',
      'description': null,
      'invite_code': 'ABC123',
      'created_by': null,
      'created_at': '2026-12-01T08:00:00Z',
      'updated_at': '2026-12-01T08:00:00Z',
    });
    expect(apt.createdBy, '');
  });

  test('AppNotification.fromJson reads the route from data', () {
    final n = AppNotification.fromJson({
      'id': 'n1',
      'user_id': 'u1',
      'type': 'chat',
      'title': 'Ada',
      'message': 'Hi',
      'is_read': false,
      'created_at': '2026-12-01T08:00:00Z',
      'data': <dynamic, dynamic>{'route': '/chat'},
    });
    expect(n.data?['route'], '/chat');
  });
}
