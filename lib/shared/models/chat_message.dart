/// Local state of a message this device is sending: its file uploading,
/// the message being saved, or failed (tap to retry). Null once the server
/// confirmed it.
enum SendStatus { uploading, sending, failed }

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.apartmentId,
    required this.userId,
    required this.message,
    required this.createdAt,
    this.updatedAt,
    this.editedAt,
    this.deletedAt,
    this.deletedBy,
    this.imagePath,
    this.attachmentPath,
    this.attachmentName,
    this.attachmentMime,
    this.attachmentSize,
    this.attachmentType,
    this.senderName,
    this.senderAvatarUrl,
    this.attachmentDeletedAt,
    this.attachmentDeletedBy,
    this.attachmentHiddenForMe = false,
    this.sendStatus,
    this.voiceDurationMs,
    this.voiceWaveform,
  });

  final String id;
  final String apartmentId;
  final String userId;

  /// Empty once the message has been deleted.
  final String message;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final DateTime? editedAt;
  final DateTime? deletedAt;
  final String? deletedBy;
  final String? imagePath;
  final String? attachmentPath;
  final String? attachmentName;
  final String? attachmentMime;
  final int? attachmentSize;
  final String? attachmentType;
  final String? senderName;
  final String? senderAvatarUrl;

  /// The file was removed for everyone (the text stays).
  final DateTime? attachmentDeletedAt;
  final String? attachmentDeletedBy;

  /// The viewer chose "Remove attachment for me".
  final bool attachmentHiddenForMe;

  /// Null once the server has the message.
  final SendStatus? sendStatus;

  /// Voice notes (attachment type 'voice', migration 011).
  final int? voiceDurationMs;

  /// Loudness bars 0-100 recorded with the voice note (up to 64).
  final List<int>? voiceWaveform;

  bool get isVoiceNote => attachmentType == 'voice';

  bool get isPending => sendStatus != null;
  bool get attachmentRemoved => attachmentDeletedAt != null;
  bool get attachmentRemovedByAdmin =>
      attachmentRemoved &&
      attachmentDeletedBy != null &&
      attachmentDeletedBy != userId;

  bool get isDeleted => deletedAt != null;
  bool get isDeletedByAdmin =>
      isDeleted && deletedBy != null && deletedBy != userId;
  bool get isEdited => editedAt != null && !isDeleted;
  bool get hasAttachment =>
      !isDeleted &&
      !attachmentHiddenForMe &&
      ((attachmentPath != null && attachmentPath!.isNotEmpty) ||
          (imagePath != null && imagePath!.isNotEmpty));

  String? get effectiveAttachmentPath =>
      (attachmentPath != null && attachmentPath!.isNotEmpty)
          ? attachmentPath
          : imagePath;

  String get effectiveAttachmentType =>
      attachmentType ?? (imagePath != null ? 'image' : 'file');

  String get formattedAttachmentSize {
    final bytes = attachmentSize ?? 0;
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static DateTime? _date(Object? v) =>
      v is String ? DateTime.tryParse(v) : null;

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: json['id'] as String,
      apartmentId: json['apartment_id'] as String,
      userId: json['user_id'] as String,
      message: (json['message'] as String?) ?? '',
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: _date(json['updated_at']),
      editedAt: _date(json['edited_at']),
      deletedAt: _date(json['deleted_at']),
      deletedBy: json['deleted_by'] as String?,
      imagePath: json['image_path'] as String?,
      attachmentPath: json['attachment_path'] as String?,
      attachmentName: json['attachment_name'] as String?,
      attachmentMime: json['attachment_mime'] as String?,
      attachmentSize: (json['attachment_size'] as num?)?.toInt(),
      attachmentType: json['attachment_type'] as String?,
      attachmentDeletedAt: _date(json['attachment_deleted_at']),
      attachmentDeletedBy: json['attachment_deleted_by'] as String?,
      voiceDurationMs: (json['voice_duration_ms'] as num?)?.toInt(),
      voiceWaveform: json['voice_waveform'] is List
          ? [
              for (final v in json['voice_waveform'] as List)
                if (v is num) v.toInt().clamp(0, 100)
            ]
          : null,
    );
  }

  ChatMessage copyWith({
    String? id,
    String? apartmentId,
    String? userId,
    String? message,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? editedAt,
    DateTime? deletedAt,
    String? deletedBy,
    String? imagePath,
    String? attachmentPath,
    String? attachmentName,
    String? attachmentMime,
    int? attachmentSize,
    String? attachmentType,
    String? senderName,
    String? senderAvatarUrl,
    DateTime? attachmentDeletedAt,
    String? attachmentDeletedBy,
    bool? attachmentHiddenForMe,
    SendStatus? sendStatus,
    bool clearSendStatus = false,
    int? voiceDurationMs,
    List<int>? voiceWaveform,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      apartmentId: apartmentId ?? this.apartmentId,
      userId: userId ?? this.userId,
      message: message ?? this.message,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      editedAt: editedAt ?? this.editedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      deletedBy: deletedBy ?? this.deletedBy,
      imagePath: imagePath ?? this.imagePath,
      attachmentPath: attachmentPath ?? this.attachmentPath,
      attachmentName: attachmentName ?? this.attachmentName,
      attachmentMime: attachmentMime ?? this.attachmentMime,
      attachmentSize: attachmentSize ?? this.attachmentSize,
      attachmentType: attachmentType ?? this.attachmentType,
      senderName: senderName ?? this.senderName,
      senderAvatarUrl: senderAvatarUrl ?? this.senderAvatarUrl,
      attachmentDeletedAt: attachmentDeletedAt ?? this.attachmentDeletedAt,
      attachmentDeletedBy: attachmentDeletedBy ?? this.attachmentDeletedBy,
      attachmentHiddenForMe:
          attachmentHiddenForMe ?? this.attachmentHiddenForMe,
      sendStatus: clearSendStatus ? null : (sendStatus ?? this.sendStatus),
      voiceDurationMs: voiceDurationMs ?? this.voiceDurationMs,
      voiceWaveform: voiceWaveform ?? this.voiceWaveform,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'apartment_id': apartmentId,
        'user_id': userId,
        'message': message,
        'created_at': createdAt.toIso8601String(),
        'edited_at': editedAt?.toIso8601String(),
        'deleted_at': deletedAt?.toIso8601String(),
        'deleted_by': deletedBy,
        'image_path': imagePath,
        'attachment_path': attachmentPath,
        'attachment_name': attachmentName,
        'attachment_mime': attachmentMime,
        'attachment_size': attachmentSize,
        'attachment_type': attachmentType,
        'voice_duration_ms': voiceDurationMs,
        'voice_waveform': voiceWaveform,
      };
}

/// When a member last received and read the apartment chat. [readAt] stays
/// null for members who turned read receipts off.
class ChatReceipt {
  const ChatReceipt({required this.userId, this.deliveredAt, this.readAt});

  final String userId;
  final DateTime? deliveredAt;
  final DateTime? readAt;

  factory ChatReceipt.fromJson(Map<String, dynamic> json) => ChatReceipt(
        userId: json['user_id'] as String,
        deliveredAt: ChatMessage._date(json['delivered_at']),
        readAt: ChatMessage._date(json['read_at']),
      );

  bool delivered(DateTime t) =>
      (deliveredAt != null && !deliveredAt!.isBefore(t)) || read(t);
  bool read(DateTime t) => readAt != null && !readAt!.isBefore(t);
}

enum ReceiptState { sent, delivered, read }

/// A message's state for its sender. [recipients] are the other members
/// who can see it; a message is read once every one of them read it.
ReceiptState receiptStateOf(
  DateTime sentAt,
  Iterable<String> recipients,
  Map<String, ChatReceipt> receipts,
) {
  final list = recipients.toList();
  if (list.isEmpty) return ReceiptState.sent;
  if (list.every((u) => receipts[u]?.read(sentAt) ?? false)) {
    return ReceiptState.read;
  }
  if (list.every((u) => receipts[u]?.delivered(sentAt) ?? false)) {
    return ReceiptState.delivered;
  }
  return ReceiptState.sent;
}
