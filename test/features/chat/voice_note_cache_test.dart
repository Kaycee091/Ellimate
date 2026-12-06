import 'dart:io';
import 'dart:typed_data';

import 'package:ellimate/features/chat/voice/voice_note_cache.dart';
import 'package:ellimate/features/chat/voice/voice_note_utils.dart';
import 'package:ellimate/features/meetings/presentation/meeting_room_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('vn_cache_test');
  });
  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  VoiceNoteCache cache({int maxBytes = 1 << 20}) =>
      VoiceNoteCache(baseDirectory: () async => tmp, maxBytes: maxBytes);

  const path = 'apt-1/user-1/msg-1.m4a';

  group('voice note cache (no repeated downloads)', () {
    test('stored once, played from the phone afterwards', () async {
      final c = cache();
      expect(await c.get(path), isNull);
      await c.put(path, Uint8List.fromList([1, 2, 3, 4]));
      final f = await c.get(path);
      expect(f, isNotNull);
      expect(await f!.readAsBytes(), [1, 2, 3, 4]);
      // A second cache instance (app restarted) still finds it.
      expect(await cache().get(path), isNotNull);
    });

    test('file names reveal nothing about apartment, sender or message', () {
      final key = VoiceNoteCache.keyFor(path);
      expect(key, isNot(contains('apt-1')));
      expect(key, isNot(contains('user-1')));
      expect(key, isNot(contains('msg-1')));
      expect(key, endsWith('.m4a'));
      expect(VoiceNoteCache.keyFor(path), key); // stable
      expect(VoiceNoteCache.keyFor('a/b/c.m4a'), isNot(key));
      // No path tricks from odd extensions.
      expect(VoiceNoteCache.keyFor('a/b/c.../../x'), isNot(contains('/')));
    });

    test('removed voice notes are forgotten', () async {
      final c = cache();
      await c.put(path, Uint8List.fromList([1]));
      await c.remove(path);
      expect(await c.get(path), isNull);
    });

    test('empty or half-written files are never played', () async {
      final c = cache();
      await c.put(path, Uint8List(0));
      expect(await c.get(path), isNull);
    });

    test('pruning drops old files, then the oldest beyond the size cap',
        () async {
      final dir = Directory('${tmp.path}/voice_notes')..createSync();
      final c = VoiceNoteCache(
          baseDirectory: () async => tmp,
          maxAge: const Duration(days: 30),
          maxBytes: 10);
      final now = DateTime(2026, 12, 5);
      File write(String name, int size, DateTime modified) {
        final f = File('${dir.path}/$name')..writeAsBytesSync(List.filled(size, 1));
        f.setLastModifiedSync(modified);
        return f;
      }

      final ancient = write('ancient', 1, now.subtract(const Duration(days: 40)));
      final older = write('older', 6, now.subtract(const Duration(days: 2)));
      final newer = write('newer', 6, now.subtract(const Duration(days: 1)));
      await c.prune(dir, now: now);
      expect(ancient.existsSync(), isFalse);
      expect(older.existsSync(), isFalse); // 12 bytes > 10: oldest goes
      expect(newer.existsSync(), isTrue);
    });
  });

  group('voice note encoding', () {
    test('speech-quality AAC: about half the size of 64 kbps', () {
      expect(VoiceNoteLimits.bitRate, 32000);
      expect(VoiceNoteLimits.sampleRate, 24000);
      // A 5-minute note stays far below the 10 MB bucket limit.
      final fiveMinutes =
          VoiceNoteLimits.bitRate / 8 * VoiceNoteLimits.maxDuration.inSeconds;
      expect(fiveMinutes, lessThan(1.3 * 1024 * 1024));
      expect(fiveMinutes, lessThan(VoiceNoteLimits.maxBytes));
    });
  });

  group('meeting room setup (LiveKit)', () {
    test('audio processing on, audio protected, video adaptive', () {
      const o = meetingRoomOptions;
      expect(o.adaptiveStream, isTrue);
      expect(o.dynacast, isTrue);
      expect(o.defaultAudioCaptureOptions.echoCancellation, isTrue);
      expect(o.defaultAudioCaptureOptions.noiseSuppression, isTrue);
      expect(o.defaultAudioCaptureOptions.autoGainControl, isTrue);
      expect(o.defaultAudioPublishOptions.dtx, isTrue);
      expect(o.defaultAudioPublishOptions.red, isTrue);
      expect(o.defaultVideoPublishOptions.simulcast, isTrue);
    });

    test('weak-connection warning only for poor or lost', () {
      expect(weakConnection(ConnectionQuality.poor), isTrue);
      expect(weakConnection(ConnectionQuality.lost), isTrue);
      expect(weakConnection(ConnectionQuality.good), isFalse);
      expect(weakConnection(ConnectionQuality.excellent), isFalse);
      expect(weakConnection(ConnectionQuality.unknown), isFalse);
    });
  });
}
