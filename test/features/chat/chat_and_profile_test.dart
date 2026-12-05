import 'package:ellimate/core/errors/app_exception.dart';
import 'package:ellimate/features/chat/data/chat_repository.dart';
import 'package:ellimate/shared/models/chat_message.dart';
import 'package:ellimate/shared/models/roommate_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ChatMessage moderation and attachments', () {
    test('detects admin-deleted vs self-deleted messages', () {
      final selfDeleted = ChatMessage.fromJson({
        'id': 'm1',
        'apartment_id': 'a1',
        'user_id': 'u1',
        'message': '',
        'created_at': '2026-12-03T10:00:00Z',
        'deleted_at': '2026-12-03T10:05:00Z',
        'deleted_by': 'u1',
      });
      expect(selfDeleted.isDeleted, isTrue);
      expect(selfDeleted.isDeletedByAdmin, isFalse);

      final adminDeleted = ChatMessage.fromJson({
        'id': 'm2',
        'apartment_id': 'a1',
        'user_id': 'u1',
        'message': '',
        'created_at': '2026-12-03T10:00:00Z',
        'deleted_at': '2026-12-03T10:05:00Z',
        'deleted_by': 'admin-1',
      });
      expect(adminDeleted.isDeleted, isTrue);
      expect(adminDeleted.isDeletedByAdmin, isTrue);
      expect(adminDeleted.hasAttachment, isFalse);
    });

    test('parses attachment metadata and formats size', () {
      final msg = ChatMessage.fromJson({
        'id': 'm3',
        'apartment_id': 'a1',
        'user_id': 'u1',
        'message': 'Lease agreement',
        'created_at': '2026-12-03T10:00:00Z',
        'attachment_path': 'a1/u1/123_lease.pdf',
        'attachment_name': 'lease.pdf',
        'attachment_mime': 'application/pdf',
        'attachment_size': 1572864,
        'attachment_type': 'document',
      });

      expect(msg.hasAttachment, isTrue);
      expect(msg.effectiveAttachmentType, 'document');
      expect(msg.formattedAttachmentSize, '1.5 MB');
    });
  });

  group('ChatRepository.validateAttachment', () {
    test('accepts supported images, documents, videos, and audio', () {
      expect(
        ChatRepository.validateAttachment(
                filename: 'photo.jpg', sizeBytes: 1024)
            .type,
        'image',
      );
      expect(
        ChatRepository.validateAttachment(filename: 'doc.pdf', sizeBytes: 2048)
            .type,
        'document',
      );
      expect(
        ChatRepository.validateAttachment(filename: 'clip.mp4', sizeBytes: 4096)
            .type,
        'video',
      );
      expect(
        ChatRepository.validateAttachment(
                filename: 'voice.mp3', sizeBytes: 4096)
            .type,
        'audio',
      );
    });

    test('accepts every other kind of file', () {
      expect(
        ChatRepository.validateAttachment(
                filename: 'IMG_0001.HEIC', sizeBytes: 1024)
            .type,
        'image',
      );
      expect(
        ChatRepository.validateAttachment(
                filename: 'note.opus', sizeBytes: 1024)
            .type,
        'audio',
      );
      expect(
        ChatRepository.validateAttachment(
                filename: 'photos.zip', sizeBytes: 1024)
            .mime,
        'application/zip',
      );
      final unknown = ChatRepository.validateAttachment(
          filename: 'data.xyz', sizeBytes: 1024);
      expect(unknown.type, 'file');
      expect(unknown.mime, 'application/octet-stream');
      // Programs are accepted too, but flagged so the app warns before opening.
      expect(
        ChatRepository.validateAttachment(filename: 'app.apk', sizeBytes: 1024)
            .type,
        'file',
      );
      expect(ChatRepository.isRiskyFile('app.apk'), isTrue);
      expect(ChatRepository.isRiskyFile('setup.EXE'), isTrue);
      expect(ChatRepository.isRiskyFile('photo.jpg'), isFalse);
      expect(ChatRepository.isRiskyFile(null), isFalse);
    });

    test('rejects empty and oversized files', () {
      expect(
        () => ChatRepository.validateAttachment(
            filename: 'empty.pdf', sizeBytes: 0),
        throwsA(isA<ValidationException>()),
      );
      expect(
        () => ChatRepository.validateAttachment(
          filename: 'huge.mp4',
          sizeBytes: ChatRepository.maxAttachmentBytes + 1,
        ),
        throwsA(isA<ValidationException>()),
      );
    });
  });

  group('RoommateProfile privacy parsing', () {
    test('handles private hidden email and optional bio', () {
      final profile = RoommateProfile.fromJson({
        'id': 'u2',
        'name': 'Ada',
        'email': null,
        'phone': null,
        'bio': 'Studying medicine',
        'role': 'member',
        'joined_at': '2026-12-01T00:00:00Z',
        'apartment_name': 'Apt 4B',
        'chores_pending': 2,
        'chores_completed': 5,
      });

      expect(profile.email, isEmpty);
      expect(profile.phone, isNull);
      expect(profile.bio, 'Studying medicine');
      expect(profile.isAdmin, isFalse);
    });
  });
}
