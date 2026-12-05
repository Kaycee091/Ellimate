class NotificationPreference {
  const NotificationPreference({
    required this.id,
    required this.userId,
    required this.laundryReminders,
    required this.chatMessages,
    required this.apartmentUpdates,
    required this.bookingConfirmations,
    this.chores = true,
    this.expenses,
    this.enabled = true,
    this.polls,
    this.membership,
    this.meetings,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String userId;
  final bool laundryReminders;
  final bool chatMessages;
  final bool apartmentUpdates;
  final bool bookingConfirmations;
  final bool chores;

  /// Null when the database does not have this setting yet (before
  /// migration 008); the app then hides the toggle.
  final bool? expenses;

  /// Master switch: off silences every category (migration 009).
  final bool enabled;

  /// Null before migration 009 (toggles hidden).
  final bool? polls;
  final bool? membership;

  /// Null before migration 011 (toggle hidden).
  final bool? meetings;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory NotificationPreference.fromJson(Map<String, dynamic> json) {
    return NotificationPreference(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      laundryReminders: (json['laundry_reminders'] as bool?) ?? true,
      chatMessages: (json['chat_messages'] as bool?) ?? true,
      apartmentUpdates: (json['apartment_updates'] as bool?) ?? true,
      bookingConfirmations: (json['booking_confirmations'] as bool?) ?? true,
      chores: (json['chores'] as bool?) ?? true,
      expenses: json.containsKey('expenses')
          ? (json['expenses'] as bool?) ?? true
          : null,
      enabled: (json['enabled'] as bool?) ?? true,
      polls:
          json.containsKey('polls') ? (json['polls'] as bool?) ?? true : null,
      membership: json.containsKey('membership')
          ? (json['membership'] as bool?) ?? true
          : null,
      meetings: json.containsKey('meetings')
          ? (json['meetings'] as bool?) ?? true
          : null,
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
    );
  }

  factory NotificationPreference.defaults(String userId) {
    final now = DateTime.now();
    return NotificationPreference(
      id: '',
      userId: userId,
      laundryReminders: true,
      chatMessages: true,
      apartmentUpdates: true,
      bookingConfirmations: true,
      chores: true,
      createdAt: now,
      updatedAt: now,
    );
  }

  NotificationPreference copyWith({
    String? id,
    String? userId,
    bool? laundryReminders,
    bool? chatMessages,
    bool? apartmentUpdates,
    bool? bookingConfirmations,
    bool? chores,
    bool? expenses,
    bool? enabled,
    bool? polls,
    bool? membership,
    bool? meetings,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return NotificationPreference(
      enabled: enabled ?? this.enabled,
      polls: polls ?? this.polls,
      membership: membership ?? this.membership,
      meetings: meetings ?? this.meetings,
      id: id ?? this.id,
      userId: userId ?? this.userId,
      laundryReminders: laundryReminders ?? this.laundryReminders,
      chatMessages: chatMessages ?? this.chatMessages,
      apartmentUpdates: apartmentUpdates ?? this.apartmentUpdates,
      bookingConfirmations: bookingConfirmations ?? this.bookingConfirmations,
      chores: chores ?? this.chores,
      expenses: expenses ?? this.expenses,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class AppNotification {
  const AppNotification({
    required this.id,
    required this.userId,
    required this.type,
    required this.title,
    required this.message,
    required this.isRead,
    required this.createdAt,
    this.data,
    this.push = true,
  });

  final String id;
  final String userId;
  final String type;
  final String title;
  final String message;
  final bool isRead;
  final DateTime createdAt;
  final Map<String, dynamic>? data;

  /// False when the user's preferences turned this kind of alert off: it is
  /// kept in the in-app list but never shown on the phone (migration 010).
  final bool push;

  /// Short category name shown on the Notifications page.
  String get categoryLabel => notificationCategoryLabel(type);

  factory AppNotification.fromJson(Map<String, dynamic> json) {
    return AppNotification(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      type: (json['type'] as String?) ?? 'general',
      title: json['title'] as String,
      message: json['message'] as String,
      isRead: (json['is_read'] as bool?) ?? false,
      createdAt: DateTime.parse(json['created_at'] as String),
      data: json['data'] is Map
          ? Map<String, dynamic>.from(json['data'] as Map)
          : null,
      push: json['push'] != false,
    );
  }

  AppNotification copyWith({
    String? id,
    String? userId,
    String? type,
    String? title,
    String? message,
    bool? isRead,
    DateTime? createdAt,
    Map<String, dynamic>? data,
  }) {
    return AppNotification(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      type: type ?? this.type,
      title: title ?? this.title,
      message: message ?? this.message,
      isRead: isRead ?? this.isRead,
      createdAt: createdAt ?? this.createdAt,
      data: data ?? this.data,
      push: push,
    );
  }
}

/// Category name for a notification type.
String notificationCategoryLabel(String type) => switch (type) {
      'chat' => 'Chat',
      'update' => 'Updates',
      'poll' => 'Polls',
      'meeting' => 'Meetings',
      'chore' => 'Chores',
      'laundry' => 'Laundry',
      'expense' => 'Expenses',
      'system' => 'Apartment',
      _ => 'General',
    };
