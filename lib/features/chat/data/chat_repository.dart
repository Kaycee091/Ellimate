import 'dart:typed_data';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/sync_logic.dart' show isPostgresReady;
import '../../../shared/models/chat_message.dart';
import '../voice/voice_note_utils.dart';

class UploadedChatAttachment {
  const UploadedChatAttachment({
    required this.path,
    required this.name,
    required this.mime,
    required this.size,
    required this.type,
    this.voiceDurationMs,
    this.voiceWaveform,
  });

  final String path;
  final String name;
  final String mime;
  final int size;
  final String type;
  final int? voiceDurationMs;
  final List<int>? voiceWaveform;
}

class ChatRepository {
  ChatRepository(this._supabase);

  final SupabaseClient _supabase;

  static const int maxAttachmentBytes = 25 * 1024 * 1024; // 25 MB

  /// Accepted, but the app warns before opening them: they can run code.
  static const Set<String> riskyExtensions = {
    'exe',
    'bat',
    'cmd',
    'sh',
    'ps1',
    'msi',
    'apk',
    'js',
    'vbs',
    'scr',
    'dll',
    'com',
    'pif',
    'jar',
    'hta',
    'cpl',
    'reg',
  };

  static const Map<String, ({String mime, String type})> _knownTypes = {
    // Images
    'jpg': (mime: 'image/jpeg', type: 'image'),
    'jpeg': (mime: 'image/jpeg', type: 'image'),
    'png': (mime: 'image/png', type: 'image'),
    'webp': (mime: 'image/webp', type: 'image'),
    'gif': (mime: 'image/gif', type: 'image'),
    // Documents
    'pdf': (mime: 'application/pdf', type: 'document'),
    'doc': (mime: 'application/msword', type: 'document'),
    'docx': (
      mime:
          'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      type: 'document'
    ),
    'xls': (mime: 'application/vnd.ms-excel', type: 'document'),
    'xlsx': (
      mime: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      type: 'document'
    ),
    'ppt': (mime: 'application/vnd.ms-powerpoint', type: 'document'),
    'pptx': (
      mime:
          'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      type: 'document'
    ),
    'txt': (mime: 'text/plain', type: 'document'),
    'csv': (mime: 'text/csv', type: 'document'),
    // Videos
    'mp4': (mime: 'video/mp4', type: 'video'),
    'mov': (mime: 'video/quicktime', type: 'video'),
    'webm': (mime: 'video/webm', type: 'video'),
    // Audio
    'mp3': (mime: 'audio/mpeg', type: 'audio'),
    'm4a': (mime: 'audio/mp4', type: 'audio'),
    'wav': (mime: 'audio/wav', type: 'audio'),
    'aac': (mime: 'audio/aac', type: 'audio'),
    'ogg': (mime: 'audio/ogg', type: 'audio'),
    'opus': (mime: 'audio/opus', type: 'audio'),
    'amr': (mime: 'audio/amr', type: 'audio'),
    'flac': (mime: 'audio/flac', type: 'audio'),
    // More images and videos (e.g. from iPhones and older Android phones)
    'heic': (mime: 'image/heic', type: 'image'),
    'heif': (mime: 'image/heif', type: 'image'),
    'bmp': (mime: 'image/bmp', type: 'image'),
    '3gp': (mime: 'video/3gpp', type: 'video'),
    'mkv': (mime: 'video/x-matroska', type: 'video'),
    'avi': (mime: 'video/x-msvideo', type: 'video'),
    // More documents and archives
    'rtf': (mime: 'application/rtf', type: 'document'),
    'odt': (mime: 'application/vnd.oasis.opendocument.text', type: 'document'),
    'ods': (
      mime: 'application/vnd.oasis.opendocument.spreadsheet',
      type: 'document'
    ),
    'odp': (
      mime: 'application/vnd.oasis.opendocument.presentation',
      type: 'document'
    ),
    'json': (mime: 'application/json', type: 'document'),
    'md': (mime: 'text/markdown', type: 'document'),
    'zip': (mime: 'application/zip', type: 'file'),
    'rar': (mime: 'application/vnd.rar', type: 'file'),
    '7z': (mime: 'application/x-7z-compressed', type: 'file'),
  };

  static String _ext(String filename) {
    final parts = filename.trim().split('.');
    return parts.length > 1 ? parts.last.toLowerCase() : '';
  }

  /// Whether opening this file could run code on the device.
  static bool isRiskyFile(String? filename) =>
      filename != null && riskyExtensions.contains(_ext(filename));

  /// Checks the size and works out the MIME type and category.
  static ({String mime, String type}) validateAttachment({
    required String filename,
    required int sizeBytes,
  }) {
    if (sizeBytes <= 0) {
      throw const ValidationException(
        message: 'The selected file is empty.',
      );
    }
    if (sizeBytes > maxAttachmentBytes) {
      throw const ValidationException(
        message: 'File is too large. Maximum attachment size is 25 MB.',
      );
    }

    // Every file type is accepted (risky ones get a warning when opened).
    return _knownTypes[_ext(filename)] ??
        (mime: 'application/octet-stream', type: 'file');
  }

  Future<List<ChatMessage>> fetchMessages({
    required String apartmentId,
    int limit = 50,
    String? beforeId,
  }) async {
    try {
      var query = _supabase
          .from('chat_messages')
          // chat_messages links to profiles twice (sender, deleted_by): name the
          // sender link or PostgREST refuses the embed as ambiguous.
          .select(
              '*, profiles!chat_messages_user_id_fkey(id, name, avatar_url)')
          .eq('apartment_id', apartmentId);

      if (beforeId != null) {
        final pivotData = await _supabase
            .from('chat_messages')
            .select('created_at')
            .eq('id', beforeId)
            .maybeSingle();
        if (pivotData != null) {
          query = query.lt('created_at', pivotData['created_at']);
        }
      }

      final data =
          await query.order('created_at', ascending: false).limit(limit);

      final messages = (data as List).map((m) {
        final profileData = m['profiles'];
        final msg = ChatMessage.fromJson(m);
        if (profileData != null) {
          return msg.copyWith(
            senderName: profileData['name'],
            senderAvatarUrl: profileData['avatar_url'],
          );
        }
        return msg;
      }).toList();

      return messages.reversed.toList();
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to load messages.',
        originalError: e,
      );
    }
  }

  Future<UploadedChatAttachment> uploadAttachment({
    required String apartmentId,
    required String userId,
    required Uint8List bytes,
    required String filename,
    /// The message id: the same message always gets the same file name, so
    /// a retry finds the file it already uploaded instead of adding a copy.
    String? fileId,
  }) async {
    final info = validateAttachment(
      filename: filename,
      sizeBytes: bytes.length,
    );

    final sanitized = filename.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final storagePath =
        '$apartmentId/$userId/${fileId ?? const Uuid().v4()}_$sanitized';

    Future<void> upload(String contentType) =>
        _supabase.storage.from(AppConstants.chatAttachmentsBucket).uploadBinary(
              storagePath,
              bytes,
              fileOptions: FileOptions(contentType: contentType, upsert: false),
            );

    try {
      try {
        await upload(info.mime);
      } on StorageException catch (e) {
        // Stored by an earlier attempt for this message: reuse it.
        if (fileId != null && _alreadyStored(e)) {
          return UploadedChatAttachment(
            path: storagePath,
            name: filename,
            mime: info.mime,
            size: bytes.length,
            type: info.type,
          );
        }
        // A bucket that still lists allowed types (before migration 007)
        // refuses e.g. ZIP files: store them as generic binary instead. The
        // message keeps the real type, so the app still shows it correctly.
        final m = e.message.toLowerCase();
        final typeRefused = e.statusCode == '415' ||
            m.contains('mime') ||
            m.contains('not supported');
        if (!typeRefused || info.mime == 'application/octet-stream') rethrow;
        await upload('application/octet-stream');
      }

      return UploadedChatAttachment(
        path: storagePath,
        name: filename,
        mime: info.mime,
        size: bytes.length,
        type: info.type,
      );
    } on StorageException catch (e) {
      final msg = e.message.toLowerCase();
      if (e.statusCode == '404' || msg.contains('bucket not found')) {
        throw const DatabaseException(
          message:
              "Chat files are not set up yet. Ask the app owner to run migrations 006 and 007 in Supabase.",
        );
      }
      throw DatabaseException(
        message: 'Upload failed: ${e.message}',
        originalError: e,
      );
    } catch (e) {
      if (e is AppException) rethrow;
      throw DatabaseException(
        message: 'Unable to upload attachment. Please try again.',
        originalError: e,
      );
    }
  }

  /// Generates a short-lived signed URL (1 hour) for private chat attachments.
  Future<String> getAttachmentSignedUrl(
    String path, {
    bool isLegacyImageBucket = false,
  }) async {
    try {
      final bucket = isLegacyImageBucket
          ? 'chat-images'
          : AppConstants.chatAttachmentsBucket;
      return await _supabase.storage.from(bucket).createSignedUrl(path, 3600);
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to load attachment.',
        originalError: e,
      );
    }
  }

  /// Uploads a voice note to the private voice-notes bucket. The path is
  /// derived from the message id, so retrying after a failure reuses the
  /// file instead of uploading a second copy.
  Future<UploadedChatAttachment> uploadVoiceNote({
    required String apartmentId,
    required String userId,
    required String messageId,
    required Uint8List bytes,
    required VoiceNoteFormat format,
    required Duration duration,
    required List<int> waveform,
  }) async {
    final problem = validateVoiceNote(
        sizeBytes: bytes.length, duration: duration, mime: format.mime);
    if (problem != null) throw ValidationException(message: problem);
    final path = voiceNotePath(
      apartmentId: apartmentId,
      userId: userId,
      messageId: messageId,
      extension: format.extension,
    );
    try {
      await _supabase.storage.from(VoiceNoteLimits.bucket).uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: format.mime, upsert: false),
          );
    } on StorageException catch (e) {
      final m = e.message.toLowerCase();
      if (!_alreadyStored(e)) {
        if (e.statusCode == '404' || m.contains('bucket not found')) {
          throw const DatabaseException(
            message:
                'Voice notes are not set up yet. Ask the app owner to run migration 011 in Supabase.',
          );
        }
        throw DatabaseException(
            message: 'Unable to upload the voice note.', originalError: e);
      }
      // Already uploaded by an earlier attempt: reuse it.
    } catch (e) {
      if (e is AppException) rethrow;
      throw DatabaseException(
          message: 'Unable to upload the voice note.', originalError: e);
    }
    return UploadedChatAttachment(
      path: path,
      name: 'Voice note',
      mime: format.mime,
      size: bytes.length,
      type: 'voice',
      voiceDurationMs: duration.inMilliseconds
          .clamp(1000, VoiceNoteLimits.maxDuration.inMilliseconds),
      voiceWaveform: downsampleWaveform(waveform),
    );
  }

  static bool _alreadyStored(StorageException e) {
    final m = e.message.toLowerCase();
    return e.statusCode == '409' ||
        m.contains('already exists') ||
        m.contains('duplicate');
  }

  /// Short-lived (10 minute) link to play a voice note. Only the sender and
  /// the apartment's members get one (storage policies, migration 011).
  Future<String> getVoiceNoteUrl(String path) async {
    try {
      return await _supabase.storage
          .from(VoiceNoteLimits.bucket)
          .createSignedUrl(path, 600);
    } catch (e) {
      throw DatabaseException(
          message: 'Unable to play the voice note.', originalError: e);
    }
  }

  /// The voice note file itself, downloaded once with the user's session
  /// (storage policies decide; no shareable link is created).
  Future<Uint8List> downloadVoiceNote(String path) async {
    try {
      return await _supabase.storage.from(VoiceNoteLimits.bucket).download(path);
    } catch (e) {
      throw DatabaseException(
          message: 'Unable to play the voice note.', originalError: e);
    }
  }

  /// Removes a recording that was never sent (best effort).
  Future<void> discardVoiceNote(String path) async {
    try {
      await _supabase.storage.from(VoiceNoteLimits.bucket).remove([path]);
    } catch (_) {}
  }

  /// [id] is generated on the device so the message shown while sending,
  /// the insert response and the realtime echo are recognised as one.
  Future<ChatMessage> sendMessage({
    required String apartmentId,
    required String userId,
    required String message,
    UploadedChatAttachment? attachment,
    String? id,
  }) async {
    try {
      final data = await _supabase
          .from('chat_messages')
          .insert({
            if (id != null) 'id': id,
            'apartment_id': apartmentId,
            'user_id': userId,
            'message': message.trim(),
            if (attachment != null) ...{
              'attachment_path': attachment.path,
              'attachment_name': attachment.name,
              'attachment_mime': attachment.mime,
              'attachment_size': attachment.size,
              'attachment_type': attachment.type,
              if (attachment.voiceDurationMs != null)
                'voice_duration_ms': attachment.voiceDurationMs,
              if (attachment.voiceWaveform != null)
                'voice_waveform': attachment.voiceWaveform,
            },
          })
          .select()
          .single();

      return ChatMessage.fromJson(data);
    } on PostgrestException catch (e) {
      // Saved by an earlier attempt whose answer was lost (same id): that
      // is the message, not a second one.
      if (id != null && e.code == '23505') {
        final existing = await _supabase
            .from('chat_messages')
            .select()
            .eq('id', id)
            .eq('user_id', userId)
            .maybeSingle();
        if (existing != null) return ChatMessage.fromJson(existing);
      }
      throw DatabaseException(
        message: 'Unable to send message. Please try again.',
        originalError: e,
      );
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to send message. Please try again.',
        originalError: e,
      );
    }
  }

  Never _throwFromDb(Object e, String fallback) {
    final msg =
        (e is PostgrestException ? e.message : e.toString()).toLowerCase();
    if (msg.contains('not_your_message')) {
      throw const AppAuthException(
        message: 'You do not have permission to modify this message.',
      );
    }
    if (msg.contains('protected_owner_message')) {
      throw const AppAuthException(
        message: "Only the main admin can remove the main admin's messages.",
      );
    }
    if (msg.contains('no_attachment')) {
      throw const ConflictException(
          message: 'This attachment was already removed.');
    }
    if (msg.contains('message_deleted')) {
      throw const ConflictException(message: 'This message was deleted.');
    }
    if (msg.contains('invalid_message')) {
      throw const ValidationException(
        message: 'Messages must be between 1 and 5000 characters.',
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

  Future<ChatMessage> editMessage({
    required String messageId,
    required String message,
  }) async {
    try {
      final data = await _supabase.rpc('edit_chat_message', params: {
        'p_message_id': messageId,
        'p_message': message.trim(),
      });
      return ChatMessage.fromJson(Map<String, dynamic>.from(data as Map));
    } catch (e) {
      _throwFromDb(e, 'Unable to edit the message. Please try again.');
    }
  }

  /// Deletes a message for everyone (the sender's own, or as an apartment
  /// admin: the database decides, and protects the main admin's messages).
  /// The stored files are removed too.
  Future<ChatMessage> deleteMessage(
    String messageId, {
    String? attachmentPath,
    String? legacyImagePath,
  }) async {
    try {
      final data = await _supabase.rpc('delete_chat_message', params: {
        'p_message_id': messageId,
      });
      final map = Map<String, dynamic>.from(data as Map);
      await _removeFiles(map['removed_paths'],
          fallback: [attachmentPath, legacyImagePath]);
      return ChatMessage.fromJson(map);
    } catch (e) {
      if (e is AppException) rethrow;
      _throwFromDb(e, 'Unable to delete the message. Please try again.');
    }
  }

  /// Removes only the attachment, for everyone (the text stays).
  Future<ChatMessage> deleteAttachment(String messageId) async {
    try {
      final data = await _supabase.rpc('delete_chat_attachment', params: {
        'p_message_id': messageId,
      });
      final map = Map<String, dynamic>.from(data as Map);
      await _removeFiles(map['removed_paths']);
      return ChatMessage.fromJson(map);
    } catch (e) {
      if (e is AppException) rethrow;
      _throwFromDb(e, 'Unable to remove the attachment. Please try again.');
    }
  }

  /// "Delete for me": hides the message (or only its attachment) for the
  /// current user. Other members still see it.
  Future<void> hideMessage(String messageId,
      {bool attachmentOnly = false}) async {
    try {
      await _supabase.rpc('hide_chat_message', params: {
        'p_message_id': messageId,
        'p_attachment_only': attachmentOnly,
      });
    } catch (e) {
      _throwFromDb(e, 'Unable to remove the message. Please try again.');
    }
  }

  /// Ids of messages whose attachment the user removed for themselves.
  Future<Set<String>> fetchHiddenAttachments(
      Iterable<String> messageIds) async {
    final ids = messageIds.where((id) => !id.startsWith('local-')).toList();
    if (ids.isEmpty) return {};
    try {
      final data = await _supabase
          .from('chat_message_hidden')
          .select('message_id')
          .eq('attachment_only', true)
          .inFilter('message_id', ids);
      return {for (final r in data as List) r['message_id'] as String};
    } catch (_) {
      return {}; // Database before migration 009
    }
  }

  /// Best effort: the database already hides the files from everyone.
  Future<void> _removeFiles(Object? paths,
      {List<String?> fallback = const []}) async {
    final list = paths is List
        ? paths.whereType<String>().toList()
        : fallback.whereType<String>().toList();
    final paths0 = list.where((p) => p.isNotEmpty).toList();
    if (paths0.isEmpty) return;
    // Old photos live in the legacy bucket; removing a missing file is a
    // no-op, so try both.
    for (final bucket in [
      AppConstants.chatAttachmentsBucket,
      'chat-images',
      VoiceNoteLimits.bucket,
    ]) {
      try {
        await _supabase.storage.from(bucket).remove(paths0);
      } catch (_) {}
    }
  }

  /// Downloads a private attachment (for opening it with another app).
  Future<Uint8List> downloadAttachment(
    String path, {
    bool isLegacyImageBucket = false,
  }) async {
    try {
      return await _supabase.storage
          .from(isLegacyImageBucket
              ? 'chat-images'
              : AppConstants.chatAttachmentsBucket)
          .download(path);
    } catch (e) {
      throw DatabaseException(
        message: 'Unable to download the attachment.',
        originalError: e,
      );
    }
  }

  // ---------------------------------------------------------------- receipts

  /// When each member last received and (if they share it) read the chat.
  Future<Map<String, ChatReceipt>> fetchReceipts(String apartmentId) async {
    try {
      final data = await _supabase
          .from('chat_receipts')
          .select('user_id, delivered_at, read_at')
          .eq('apartment_id', apartmentId);
      return {
        for (final r in data as List)
          r['user_id'] as String:
              ChatReceipt.fromJson(Map<String, dynamic>.from(r as Map)),
      };
    } catch (_) {
      return {}; // Database before migration 009
    }
  }

  /// The app has the chat's latest messages (best effort).
  Future<void> markDelivered(String apartmentId) async {
    try {
      await _supabase
          .rpc('mark_chat_delivered', params: {'p_apartment_id': apartmentId});
    } catch (_) {}
  }

  Future<bool> fetchReadReceiptsSetting() async {
    try {
      final row = await _supabase
          .from('user_settings')
          .select('read_receipts')
          .maybeSingle();
      return (row?['read_receipts'] as bool?) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> setReadReceipts(bool enabled) async {
    try {
      await _supabase.rpc('set_read_receipts', params: {'p_enabled': enabled});
    } catch (e) {
      final m = e.toString().toLowerCase();
      if (m.contains('pgrst202') || m.contains('could not find the function')) {
        throw const DatabaseException(
          message:
              'Read receipts need the latest database update (migration 009).',
        );
      }
      _throwFromDb(e, 'Unable to save the setting. Please try again.');
    }
  }

  RealtimeChannel subscribeToReceipts({
    required String apartmentId,
    required void Function(ChatReceipt receipt) onReceipt,
  }) {
    return _supabase
        .channel(
            'receipts:$apartmentId:${DateTime.now().microsecondsSinceEpoch}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_receipts',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'apartment_id',
            value: apartmentId,
          ),
          callback: (payload) {
            if (payload.newRecord.isNotEmpty) {
              onReceipt(ChatReceipt.fromJson(payload.newRecord));
            }
          },
        )
        .subscribe();
  }

  /// "Delete for me" made on another of the user's devices.
  RealtimeChannel subscribeToHidden({
    required String userId,
    required void Function(String messageId, bool attachmentOnly) onHidden,
  }) {
    return _supabase
        .channel('hidden:$userId:${DateTime.now().microsecondsSinceEpoch}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_message_hidden',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: userId,
          ),
          callback: (payload) {
            final r = payload.newRecord;
            if (r.isNotEmpty && r['message_id'] is String) {
              onHidden(r['message_id'] as String, r['attachment_only'] == true);
            }
          },
        )
        .subscribe();
  }

  /// Records that the user has read the chat up to now (also clears the
  /// chat notifications). Best effort.
  Future<void> markRead(String apartmentId) async {
    try {
      await _supabase
          .rpc('mark_chat_read', params: {'p_apartment_id': apartmentId});
    } catch (_) {}
  }

  /// Messages from roommates since the user last opened the chat.
  Future<int> unreadCount(String apartmentId) async {
    try {
      final n = await _supabase.rpc('get_chat_unread_count',
          params: {'p_apartment_id': apartmentId});
      return (n as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  RealtimeChannel subscribeToMessages({
    required String apartmentId,
    required void Function(ChatMessage message) onMessage,
    void Function(ChatMessage message)? onChanged,
    void Function(RealtimeSubscribeStatus status)? onStatus,
    /// The server is now delivering database changes (comes shortly after
    /// `subscribed`; changes made in between are not delivered).
    void Function()? onReady,
  }) {
    final filter = PostgresChangeFilter(
      type: PostgresChangeFilterType.eq,
      column: 'apartment_id',
      value: apartmentId,
    );
    return _supabase
        .channel('chat:$apartmentId:${DateTime.now().microsecondsSinceEpoch}')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'chat_messages',
          filter: filter,
          callback: (payload) {
            if (payload.newRecord.isNotEmpty) {
              final msg = ChatMessage.fromJson(payload.newRecord);
              onMessage(msg);
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'chat_messages',
          filter: filter,
          callback: (payload) {
            if (payload.newRecord.isNotEmpty && onChanged != null) {
              onChanged(ChatMessage.fromJson(payload.newRecord));
            }
          },
        )
        .onSystemEvents((payload) {
          if (isPostgresReady(payload)) onReady?.call();
        })
        .subscribe((status, _) => onStatus?.call(status));
  }
}
