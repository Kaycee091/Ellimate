import 'package:flutter/material.dart' show TimeOfDay;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/errors/app_exception.dart';
import '../../../shared/models/chore.dart';

class ChoresRepository {
  ChoresRepository(this._supabase);

  final SupabaseClient _supabase;

  static const _select = '*, chore_assignees(user_id)';

  Never _throwFromDb(Object e, String fallback) {
    final msg =
        (e is PostgrestException ? '${e.message} ${e.code}' : e.toString())
            .toLowerCase();
    if (msg.contains('assignee_not_member')) {
      throw const ValidationException(
        message: 'One of those roommates is no longer in this apartment.',
      );
    }
    if (msg.contains('invalid_category')) {
      throw const ValidationException(
        message: 'That category no longer exists. Pick another one.',
      );
    }
    if (msg.contains('not_your_chore')) {
      throw const AppAuthException(
        message: 'Only the people this chore is assigned to can complete it.',
      );
    }
    if (msg.contains('chore_not_found')) {
      throw const NotFoundException(message: 'This chore no longer exists.');
    }
    if (msg.contains('chores_series_due_unique')) {
      throw const ConflictException(
        message: 'This repeating chore already has a copy due on that date.',
      );
    }
    if (msg.contains('chore_categories_apartment_name') ||
        msg.contains('23505')) {
      throw const ConflictException(
        message: 'That already exists.',
      );
    }
    if (msg.contains('row-level security') ||
        msg.contains('42501') ||
        msg.contains('unauthorized') ||
        msg.contains('not_authenticated')) {
      throw const AppAuthException(
        message: "You don't have permission to change this chore. Ask an admin.",
      );
    }
    if (msg.contains('socket') ||
        msg.contains('failed host lookup') ||
        msg.contains('failed to fetch') ||
        msg.contains('connection')) {
      throw const NetworkException();
    }
    throw DatabaseException(message: fallback, originalError: e);
  }

  Future<List<Chore>> fetchChores(String apartmentId) async {
    try {
      final data = await _supabase
          .from('chores')
          .select(_select)
          .eq('apartment_id', apartmentId)
          .order('due_date', ascending: true)
          .order('due_time', ascending: true, nullsFirst: false)
          .limit(500);
      return (data as List)
          .map((c) => Chore.fromJson(c as Map<String, dynamic>))
          .toList();
    } catch (e) {
      _throwFromDb(e, 'Unable to load chores.');
    }
  }

  /// Rolls recurring chores forward (safe to call any number of times).
  Future<void> refreshSchedule(String apartmentId) async {
    try {
      await _supabase.rpc('refresh_chore_schedule', params: {
        'p_apartment_id': apartmentId,
        'p_today': Chore.formatDate(DateTime.now()),
      });
    } catch (_) {
      // Not fatal: the list still loads, and pg_cron also rolls them.
    }
  }

  /// The parameters sent to the `save_chore` function.
  static Map<String, dynamic> saveParams({
    String? choreId,
    required String apartmentId,
    required String title,
    String? description,
    required ChoreCategory category,
    String? customCategoryId,
    List<String> assignees = const [],
    required DateTime dueDate,
    TimeOfDay? dueTime,
    required ChoreRecurrence recurrence,
    int recurrenceInterval = 1,
  }) {
    final desc = (description ?? '').trim();
    final String categoryValue;
    if (customCategoryId != null) {
      categoryValue = ChoreCategory.custom.value;
    } else if (category == ChoreCategory.custom) {
      categoryValue = ChoreCategory.other.value;
    } else {
      categoryValue = category.value;
    }
    return {
      'p_apartment_id': apartmentId,
      'p_chore_id': choreId,
      'p_title': title.trim(),
      'p_description': desc.isEmpty ? null : desc,
      'p_category': categoryValue,
      'p_custom_category_id': customCategoryId,
      'p_assignees': assignees.toSet().toList(),
      'p_due_date': Chore.formatDate(dueDate),
      'p_due_time': Chore.formatTime(dueTime),
      'p_recurrence': recurrence.value,
      'p_recurrence_interval': recurrence == ChoreRecurrence.none
          ? 1
          : recurrenceInterval.clamp(1, 365),
    };
  }

  /// Creates ([choreId] null) or updates a chore. Admin only.
  /// Empty [assignees] means everyone in the apartment.
  Future<Chore> saveChore({
    String? choreId,
    required String apartmentId,
    required String title,
    String? description,
    required ChoreCategory category,
    String? customCategoryId,
    List<String> assignees = const [],
    required DateTime dueDate,
    TimeOfDay? dueTime,
    required ChoreRecurrence recurrence,
    int recurrenceInterval = 1,
  }) async {
    if (title.trim().isEmpty) {
      throw const ValidationException(message: 'Give the chore a title.');
    }
    try {
      final data = await _supabase.rpc(
        'save_chore',
        params: saveParams(
          choreId: choreId,
          apartmentId: apartmentId,
          title: title,
          description: description,
          category: category,
          customCategoryId: customCategoryId,
          assignees: assignees,
          dueDate: dueDate,
          dueTime: dueTime,
          recurrence: recurrence,
          recurrenceInterval: recurrenceInterval,
        ),
      );
      return Chore.fromJson(Map<String, dynamic>.from(data as Map));
    } catch (e) {
      _throwFromDb(e, 'Unable to save the chore.');
    }
  }

  /// Changes only who a chore is assigned to, keeping everything else.
  Future<Chore> reassign(Chore chore, List<String> assignees) => saveChore(
        choreId: chore.id,
        apartmentId: chore.apartmentId,
        title: chore.title,
        description: chore.description,
        category: chore.category,
        customCategoryId: chore.customCategoryId,
        assignees: assignees,
        dueDate: chore.dueDate,
        dueTime: chore.dueTime,
        recurrence: chore.recurrence,
        recurrenceInterval: chore.recurrenceInterval,
      );

  Future<void> deleteChore(String choreId) async {
    try {
      final rows = await _supabase
          .from('chores')
          .delete()
          .eq('id', choreId)
          .select('id');
      if ((rows as List).isEmpty) {
        throw const AppAuthException(
          message: "You don't have permission to delete this chore.",
        );
      }
    } on AppException {
      rethrow;
    } catch (e) {
      _throwFromDb(e, 'Unable to delete the chore.');
    }
  }

  Future<Chore> setCompleted(String choreId, bool completed) async {
    try {
      final data = await _supabase.rpc('set_chore_completed', params: {
        'p_chore_id': choreId,
        'p_completed': completed,
      });
      return Chore.fromJson(Map<String, dynamic>.from(data as Map));
    } catch (e) {
      _throwFromDb(e, 'Unable to update the chore.');
    }
  }

  // ---------------------------------------------------------------------------
  // Apartment categories
  // ---------------------------------------------------------------------------

  Future<List<ChoreCategoryOption>> fetchCategories(String apartmentId) async {
    try {
      final data = await _supabase
          .from('chore_categories')
          .select('id, name')
          .eq('apartment_id', apartmentId)
          .order('name');
      return (data as List)
          .map((c) => ChoreCategoryOption.fromJson(c as Map<String, dynamic>))
          .toList();
    } catch (e) {
      _throwFromDb(e, 'Unable to load chore categories.');
    }
  }

  Future<ChoreCategoryOption> addCategory({
    required String apartmentId,
    required String name,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 40) {
      throw const ValidationException(
        message: 'Category names must be 1 to 40 characters.',
      );
    }
    try {
      final data = await _supabase
          .from('chore_categories')
          .insert({
            'apartment_id': apartmentId,
            'name': trimmed,
            'created_by': _supabase.auth.currentUser?.id,
          })
          .select('id, name')
          .single();
      return ChoreCategoryOption.fromJson(data);
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('23505') || msg.contains('duplicate')) {
        throw const ConflictException(
          message: 'A category with that name already exists.',
        );
      }
      _throwFromDb(e, 'Unable to add the category.');
    }
  }

  Future<void> deleteCategory(String categoryId) async {
    try {
      final rows = await _supabase
          .from('chore_categories')
          .delete()
          .eq('id', categoryId)
          .select('id');
      if ((rows as List).isEmpty) {
        throw const AppAuthException(
          message: 'Only apartment admins can delete categories.',
        );
      }
    } on AppException {
      rethrow;
    } catch (e) {
      _throwFromDb(e, 'Unable to delete the category.');
    }
  }

  // ---------------------------------------------------------------------------
  // Completion history
  // ---------------------------------------------------------------------------

  /// Most recent completions first (kept even after a chore is deleted).
  Future<List<ChoreCompletion>> fetchHistory(String apartmentId,
      {int limit = 100}) async {
    try {
      final data = await _supabase
          .from('chore_completions')
          .select()
          .eq('apartment_id', apartmentId)
          .order('completed_at', ascending: false)
          .limit(limit);
      return (data as List)
          .map((c) => ChoreCompletion.fromJson(c as Map<String, dynamic>))
          .toList();
    } catch (e) {
      _throwFromDb(e, 'Unable to load chore history.');
    }
  }

  RealtimeChannel subscribe({
    required String apartmentId,
    required void Function() onChange,
  }) {
    return _supabase
        .channel('chores:$apartmentId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'chores',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'apartment_id',
            value: apartmentId,
          ),
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'chores',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'apartment_id',
            value: apartmentId,
          ),
          callback: (_) => onChange(),
        )
        // Realtime cannot filter DELETE events by column, so listen to all
        // deletes (they carry only the row id) and just reload.
        .onPostgresChanges(
          event: PostgresChangeEvent.delete,
          schema: 'public',
          table: 'chores',
          callback: (_) => onChange(),
        )
        .subscribe();
  }
}
