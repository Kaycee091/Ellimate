import 'package:flutter/material.dart';

enum ChoreCategory {
  kitchenCleaning(
      'kitchen_cleaning', 'Kitchen cleaning', Icons.kitchen_rounded),
  bathroomCleaning(
      'bathroom_cleaning', 'Bathroom cleaning', Icons.bathtub_rounded),
  sweeping('sweeping', 'Sweeping', Icons.cleaning_services_rounded),
  mopping('mopping', 'Mopping', Icons.water_drop_rounded),
  wasteDisposal(
      'waste_disposal', 'Waste disposal', Icons.delete_outline_rounded),
  washingDishes('washing_dishes', 'Washing dishes', Icons.local_dining_rounded),
  laundryAreaCleaning('laundry_area_cleaning', 'Laundry area cleaning',
      Icons.local_laundry_service_rounded),
  generalCleaning(
      'general_cleaning', 'General cleaning', Icons.auto_awesome_rounded),
  other('other', 'Other', Icons.task_alt_rounded),

  /// One of the apartment's own categories (see [ChoreCategoryOption]).
  custom('custom', 'Custom', Icons.label_rounded);

  const ChoreCategory(this.value, this.displayName, this.icon);
  final String value;
  final String displayName;
  final IconData icon;

  /// The built-in categories an admin can pick directly.
  static List<ChoreCategory> get builtIn =>
      values.where((c) => c != ChoreCategory.custom).toList();

  static ChoreCategory fromValue(String? value) => ChoreCategory.values
      .firstWhere((c) => c.value == value, orElse: () => ChoreCategory.other);
}

/// A category an apartment admin created.
class ChoreCategoryOption {
  const ChoreCategoryOption({required this.id, required this.name});
  final String id;
  final String name;

  factory ChoreCategoryOption.fromJson(Map<String, dynamic> json) =>
      ChoreCategoryOption(
        id: json['id'] as String,
        name: (json['name'] as String?)?.trim() ?? '',
      );
}

enum ChoreRecurrence {
  none('none', 'Does not repeat', ''),
  daily('daily', 'Daily', 'day'),
  weekly('weekly', 'Weekly', 'week'),
  monthly('monthly', 'Monthly', 'month');

  const ChoreRecurrence(this.value, this.displayName, this.unit);
  final String value;
  final String displayName;

  /// Singular unit for "every N ..." labels.
  final String unit;

  /// "Weekly", or "Every 2 weeks" when [interval] > 1.
  String label(int interval) {
    if (this == ChoreRecurrence.none) return displayName;
    if (interval <= 1) return displayName;
    return 'Every $interval ${unit}s';
  }

  static ChoreRecurrence fromValue(String? value) => ChoreRecurrence.values
      .firstWhere((r) => r.value == value, orElse: () => ChoreRecurrence.none);
}

class Chore {
  const Chore({
    required this.id,
    required this.apartmentId,
    required this.seriesId,
    required this.title,
    this.description,
    required this.category,
    this.customCategoryId,
    this.assignees = const [],
    this.createdBy,
    required this.dueDate,
    this.dueTime,
    required this.recurrence,
    this.recurrenceInterval = 1,
    required this.isCompleted,
    this.completedAt,
    this.completedBy,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String apartmentId;
  final String seriesId;
  final String title;
  final String? description;
  final ChoreCategory category;

  /// Set when [category] is one of the apartment's own categories.
  final String? customCategoryId;

  /// The roommates responsible. Empty means everyone in the apartment.
  final List<String> assignees;
  final String? createdBy;

  /// Local calendar date the chore is due.
  final DateTime dueDate;

  /// Optional local time of day ("HH:mm").
  final TimeOfDay? dueTime;
  final ChoreRecurrence recurrence;

  /// Repeat every N days / weeks / months.
  final int recurrenceInterval;
  final bool isCompleted;
  final DateTime? completedAt;
  final String? completedBy;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get isForEveryone => assignees.isEmpty;

  bool isAssignedTo(String? userId) =>
      userId != null && assignees.contains(userId);

  String get recurrenceLabel => recurrence.label(recurrenceInterval);

  /// When the chore stops being on time: the due time, or the end of the
  /// due day when no time is set.
  DateTime get deadline {
    final t = dueTime;
    if (t == null) {
      return DateTime(dueDate.year, dueDate.month, dueDate.day)
          .add(const Duration(days: 1));
    }
    return DateTime(dueDate.year, dueDate.month, dueDate.day, t.hour, t.minute);
  }

  bool isOverdue([DateTime? now]) =>
      !isCompleted && (now ?? DateTime.now()).isAfter(deadline);

  /// Whether [userId] may tick this chore off (admins always can).
  bool canComplete(String? userId, {required bool isAdmin}) =>
      isAdmin || isForEveryone || isAssignedTo(userId);

  static TimeOfDay? _parseTime(Object? value) {
    if (value is! String || value.isEmpty) return null;
    final parts = value.split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  static String formatDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String? formatTime(TimeOfDay? t) => t == null
      ? null
      : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

  static List<String> _parseAssignees(Map<String, dynamic> json) {
    final raw = json['chore_assignees'];
    final ids = <String>{};
    if (raw is List) {
      for (final a in raw) {
        if (a is Map && a['user_id'] is String) ids.add(a['user_id'] as String);
      }
    }
    // Rows written by older app versions only have the single column.
    if (raw is! List && json['assigned_to'] is String) {
      ids.add(json['assigned_to'] as String);
    }
    return ids.toList()..sort();
  }

  factory Chore.fromJson(Map<String, dynamic> json) {
    final date = DateTime.parse(json['due_date'] as String);
    return Chore(
      id: json['id'] as String,
      apartmentId: json['apartment_id'] as String,
      seriesId: (json['series_id'] as String?) ?? json['id'] as String,
      title: json['title'] as String,
      description: json['description'] as String?,
      category: ChoreCategory.fromValue(json['category'] as String?),
      customCategoryId: json['custom_category_id'] as String?,
      assignees: _parseAssignees(json),
      createdBy: json['created_by'] as String?,
      dueDate: DateTime(date.year, date.month, date.day),
      dueTime: _parseTime(json['due_time']),
      recurrence: ChoreRecurrence.fromValue(json['recurrence'] as String?),
      recurrenceInterval: (json['recurrence_interval'] as num?)?.toInt() ?? 1,
      isCompleted: json['status'] == 'completed',
      completedAt: json['completed_at'] != null
          ? DateTime.parse(json['completed_at'] as String)
          : null,
      completedBy: json['completed_by'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
    );
  }
}

/// One entry of the apartment's chore completion history.
class ChoreCompletion {
  const ChoreCompletion({
    required this.id,
    this.choreId,
    required this.title,
    required this.dueDate,
    this.completedBy,
    required this.completedAt,
    this.undoneAt,
  });

  final String id;

  /// Null once the chore itself was deleted (the history stays).
  final String? choreId;
  final String title;
  final DateTime dueDate;
  final String? completedBy;
  final DateTime completedAt;

  /// Set when the chore was marked as not done again.
  final DateTime? undoneAt;

  bool get wasUndone => undoneAt != null;

  factory ChoreCompletion.fromJson(Map<String, dynamic> json) {
    final d = DateTime.parse(json['due_date'] as String);
    return ChoreCompletion(
      id: json['id'] as String,
      choreId: json['chore_id'] as String?,
      title: json['title'] as String,
      dueDate: DateTime(d.year, d.month, d.day),
      completedBy: json['completed_by'] as String?,
      completedAt: DateTime.parse(json['completed_at'] as String),
      undoneAt: json['undone_at'] != null
          ? DateTime.parse(json['undone_at'] as String)
          : null,
    );
  }
}
