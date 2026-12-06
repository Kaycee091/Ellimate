enum BookingStatus {
  upcoming,
  current,
  completed,
  cancelled;

  static BookingStatus fromString(String value) {
    switch (value) {
      case 'current':
        return BookingStatus.current;
      case 'completed':
        return BookingStatus.completed;
      case 'cancelled':
        return BookingStatus.cancelled;
      default:
        return BookingStatus.upcoming;
    }
  }

  String get value {
    switch (this) {
      case BookingStatus.upcoming:
        return 'upcoming';
      case BookingStatus.current:
        return 'current';
      case BookingStatus.completed:
        return 'completed';
      case BookingStatus.cancelled:
        return 'cancelled';
    }
  }
}

class LaundryBooking {
  const LaundryBooking({
    required this.id,
    required this.apartmentId,
    required this.userId,
    required this.bookingDate,
    required this.startTime,
    required this.endTime,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.userName,
    this.userAvatarUrl,
    this.tzOffsetMinutes,
    this.endedAt,
  });

  final String id;
  final String apartmentId;
  final String userId;
  final DateTime bookingDate;
  final String startTime;
  final String endTime;
  final BookingStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? userName;
  final String? userAvatarUrl;

  /// The booker's UTC offset when booking (minutes); the times above are
  /// wall-clock times in that zone.
  final int? tzOffsetMinutes;

  /// When the slot ended, as an instant (from the server; history only).
  final DateTime? endedAt;

  factory LaundryBooking.fromJson(Map<String, dynamic> json) {
    // booking_date can be "2025-09-30" or a full ISO string
    final dateRaw = json['booking_date'] as String;
    final DateTime parsedDate = dateRaw.length == 10
        ? DateTime.parse('${dateRaw}T00:00:00')
        : DateTime.parse(dateRaw);

    // Handle updated_at being nullable
    final updatedRaw = json['updated_at'] as String?;
    final DateTime updatedAt = updatedRaw != null
        ? DateTime.parse(updatedRaw)
        : DateTime.parse(json['created_at'] as String);

    return LaundryBooking(
      id: json['id'] as String,
      apartmentId: json['apartment_id'] as String,
      userId: json['user_id'] as String,
      bookingDate: parsedDate,
      startTime: json['start_time'] as String,
      endTime: json['end_time'] as String,
      status: BookingStatus.fromString(json['status'] as String? ?? 'upcoming'),
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: updatedAt,
      tzOffsetMinutes: (json['tz_offset_minutes'] as num?)?.toInt(),
      endedAt: json['ended_at'] == null
          ? null
          : DateTime.parse(json['ended_at'] as String),
    );
  }

  LaundryBooking copyWith({
    String? id,
    String? apartmentId,
    String? userId,
    DateTime? bookingDate,
    String? startTime,
    String? endTime,
    BookingStatus? status,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? userName,
    String? userAvatarUrl,
  }) {
    return LaundryBooking(
      id: id ?? this.id,
      apartmentId: apartmentId ?? this.apartmentId,
      userId: userId ?? this.userId,
      bookingDate: bookingDate ?? this.bookingDate,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      status: status ?? this.status,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      userName: userName ?? this.userName,
      userAvatarUrl: userAvatarUrl ?? this.userAvatarUrl,
      tzOffsetMinutes: tzOffsetMinutes,
      endedAt: endedAt,
    );
  }

  String get timeRange => '$startTime - $endTime';

  /// Local start of the slot (booking times are stored as local wall-clock).
  DateTime get startDateTime => _combine(startTime);

  /// Local end of the slot.
  DateTime get endDateTime => _combine(endTime);

  DateTime _combine(String time) {
    final parts = time.split(':');
    final hour = int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 0;
    final minute = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
    return DateTime(bookingDate.year, bookingDate.month, bookingDate.day)
        .add(Duration(hours: hour, minutes: minute));
  }

  /// Status derived from the clock, so the UI is correct even if the
  /// server-side scheduler hasn't updated the row yet.
  BookingStatus effectiveStatus([DateTime? now]) {
    if (status == BookingStatus.cancelled) return BookingStatus.cancelled;
    final t = now ?? DateTime.now();
    if (!t.isBefore(endDateTime)) return BookingStatus.completed;
    if (!t.isBefore(startDateTime)) return BookingStatus.current;
    return BookingStatus.upcoming;
  }
}
