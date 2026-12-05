import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/errors/app_exception.dart';
import '../../../shared/models/user_profile.dart';
import '../../../shared/models/notification_preference.dart';

class ProfileRepository {
  ProfileRepository(this._supabase);

  final SupabaseClient _supabase;

  Future<UserProfile?> fetchProfile(String userId) async {
    try {
      final data = await _supabase
          .from('profiles')
          .select()
          .eq('id', userId)
          .maybeSingle();

      if (data == null) return null;
      return UserProfile.fromJson(data);
    } catch (e) {
      return null;
    }
  }

  /// The user's own phone number (shared only with their apartment admins).
  Future<String?> fetchPhone(String userId) async {
    try {
      final data = await _supabase
          .from('profile_contact')
          .select('phone')
          .eq('user_id', userId)
          .maybeSingle();
      return data?['phone'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Saves (or with an empty value, removes) the user's phone number.
  Future<void> savePhone({required String userId, String? phone}) async {
    final value = (phone ?? '').trim();
    try {
      if (value.isEmpty) {
        await _supabase.from('profile_contact').upsert({
          'user_id': userId,
          'phone': null,
          'updated_at': DateTime.now().toIso8601String(),
        });
      } else {
        await _supabase.from('profile_contact').upsert({
          'user_id': userId,
          'phone': value,
          'updated_at': DateTime.now().toIso8601String(),
        });
      }
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('check') || msg.contains('23514')) {
        throw const ValidationException(
          message: 'Please enter a valid phone number.',
        );
      }
      throw DatabaseException(
        message: 'Unable to save your phone number.',
        originalError: e,
      );
    }
  }

  Future<Map<String, String?>> fetchContactSettings(String userId) async {
    try {
      final data = await _supabase
          .from('profile_contact')
          .select(
              'phone, bio, phone_visibility, bio_visibility, email_visibility')
          .eq('user_id', userId)
          .maybeSingle();
      if (data == null) return {};
      return {
        'phone': data['phone'] as String?,
        'bio': data['bio'] as String?,
        'phone_visibility': data['phone_visibility'] as String?,
        'bio_visibility': data['bio_visibility'] as String?,
        'email_visibility': data['email_visibility'] as String?,
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> saveContactSettings({
    required String userId,
    required String phone,
    required String bio,
    required String phoneVisibility,
    required String bioVisibility,
    required String emailVisibility,
  }) async {
    try {
      final cleanPhone = phone.trim();
      final cleanBio = bio.trim();
      await _supabase.from('profile_contact').upsert({
        'user_id': userId,
        'phone': cleanPhone.isEmpty ? null : cleanPhone,
        'bio': cleanBio.isEmpty ? null : cleanBio,
        'phone_visibility': phoneVisibility,
        'bio_visibility': bioVisibility,
        'email_visibility': emailVisibility,
        'updated_at': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('check') || msg.contains('23514')) {
        throw const ValidationException(
          message: 'Please enter a valid phone number or bio.',
        );
      }
      throw DatabaseException(
        message: 'Unable to save your contact & privacy settings.',
        originalError: e,
      );
    }
  }

  Future<UserProfile> updateProfile({
    required String userId,
    required String name,
  }) async {
    try {
      final data = await _supabase
          .from('profiles')
          .update({
            'name': name.trim(),
            'updated_at': DateTime.now().toIso8601String(),
          })
          .eq('id', userId)
          .select()
          .single();

      return UserProfile.fromJson(data);
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to update profile. Please try again.',
        originalError: e,
      );
    }
  }

  Future<String> uploadProfileImage({
    required String userId,
    required XFile image,
  }) async {
    try {
      final bytes = await image.readAsBytes();
      if (bytes.isEmpty) {
        throw const DatabaseException(
          message:
              'The selected image is empty. Please choose a different file.',
        );
      }

      String ext = 'jpg';
      String contentType = 'image/jpeg';

      final nameParts = image.name.split('.');
      final rawExt = nameParts.length > 1 ? nameParts.last.toLowerCase() : '';
      switch (rawExt) {
        case 'png':
          ext = 'png';
          contentType = 'image/png';
          break;
        case 'webp':
          ext = 'webp';
          contentType = 'image/webp';
          break;
        case 'gif':
          ext = 'gif';
          contentType = 'image/gif';
          break;
        case 'jpeg':
        case 'jpg':
        default:
          ext = 'jpg';
          contentType = 'image/jpeg';
          break;
      }

      final path = '$userId/avatar.$ext';

      await _supabase.storage.from('profile-images').uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(
              contentType: contentType,
              upsert: true,
            ),
          );

      final baseUrl =
          _supabase.storage.from('profile-images').getPublicUrl(path);

      // Add a timestamp query parameter to bust browser and network image cache
      final url = '$baseUrl?t=${DateTime.now().millisecondsSinceEpoch}';

      // Update profile with new avatar URL
      await _supabase.from('profiles').update({
        'avatar_url': url,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', userId);

      return url;
    } on StorageException catch (e) {
      final msg = e.message.toLowerCase();
      if (e.statusCode == '404' ||
          msg.contains('bucket not found') ||
          msg.contains('nosuchbucket')) {
        throw DatabaseException(
          message:
              "Storage bucket 'profile-images' does not exist in Supabase. Please run the 002_storage_setup.sql script in your Supabase SQL Editor.",
          originalError: e,
        );
      }
      throw DatabaseException(
        message: 'Storage upload failed: ${e.message}',
        originalError: e,
      );
    } catch (e) {
      if (e is AppException) rethrow;
      throw DatabaseException(
        message: 'Unable to upload profile image: ${e.toString()}',
        originalError: e,
      );
    }
  }

  Future<NotificationPreference?> fetchNotificationPreferences(
    String userId,
  ) async {
    try {
      final data = await _supabase
          .from('notification_preferences')
          .select()
          .eq('user_id', userId)
          .maybeSingle();

      if (data == null) return null;
      return NotificationPreference.fromJson(data);
    } catch (e) {
      return null;
    }
  }

  Future<NotificationPreference> updateNotificationPreferences({
    required String userId,
    required bool laundryReminders,
    required bool chatMessages,
    required bool apartmentUpdates,
    required bool bookingConfirmations,
    bool? chores,
    bool? expenses,
    bool? enabled,
    bool? polls,
    bool? membership,
    bool? meetings,
  }) async {
    try {
      final existing = await _supabase
          .from('notification_preferences')
          .select('id')
          .eq('user_id', userId)
          .maybeSingle();

      final updateData = {
        'user_id': userId,
        'laundry_reminders': laundryReminders,
        'chat_messages': chatMessages,
        'apartment_updates': apartmentUpdates,
        'booking_confirmations': bookingConfirmations,
        if (chores != null) 'chores': chores,
        if (expenses != null) 'expenses': expenses,
        if (enabled != null) 'enabled': enabled,
        if (polls != null) 'polls': polls,
        if (membership != null) 'membership': membership,
        if (meetings != null) 'meetings': meetings,
        'updated_at': DateTime.now().toIso8601String(),
      };

      Map<String, dynamic> data;
      if (existing != null) {
        data = await _supabase
            .from('notification_preferences')
            .update(updateData)
            .eq('user_id', userId)
            .select()
            .single();
      } else {
        data = await _supabase
            .from('notification_preferences')
            .insert(updateData)
            .select()
            .single();
      }

      return NotificationPreference.fromJson(data);
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to save notification preferences.',
        originalError: e,
      );
    }
  }

  Future<void> saveDeviceToken({
    required String userId,
    required String token,
    required String platform,
  }) async {
    try {
      // Moves the token to this account if another account used this phone
      // before (so pushes never reach the wrong person).
      await _supabase.rpc('register_device_token', params: {
        'p_token': token,
        'p_platform': platform,
      });
      return;
    } catch (_) {
      // Database before migration 009: plain upsert below
    }
    try {
      await _supabase.from('device_tokens').upsert({
        'user_id': userId,
        'token': token,
        'platform': platform,
        'updated_at': DateTime.now().toIso8601String(),
      }, onConflict: 'user_id, token');
    } catch (e) {
      // Non-critical - don't throw
    }
  }

  Future<List<AppNotification>> fetchNotifications(String userId) async {
    try {
      final data = await _supabase
          .from('notifications')
          .select()
          .eq('user_id', userId)
          .order('created_at', ascending: false)
          .limit(50);

      return (data as List).map((n) => AppNotification.fromJson(n)).toList();
    } catch (e) {
      return [];
    }
  }

  Future<void> markNotificationRead(String notificationId) async {
    try {
      await _supabase
          .from('notifications')
          .update({'is_read': true}).eq('id', notificationId);
    } catch (_) {}
  }

  Future<void> markAllNotificationsRead(String userId) async {
    try {
      await _supabase
          .from('notifications')
          .update({'is_read': true})
          .eq('user_id', userId)
          .eq('is_read', false);
    } catch (_) {}
  }
}
