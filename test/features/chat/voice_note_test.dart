import 'dart:io';

import 'package:ellimate/features/chat/voice/voice_note_utils.dart';
import 'package:ellimate/features/chat/voice/waveform_view.dart';
import 'package:ellimate/shared/models/chat_message.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _row({
  String type = 'voice',
  Object? duration = 12500,
  Object? waveform = const [0, 40, 100, 250, -3],
}) =>
    {
      'id': 'm1',
      'apartment_id': 'a1',
      'user_id': 'u1',
      'message': '',
      'created_at': '2026-12-05T10:00:00Z',
      'attachment_path': 'a1/u1/voice_m1.m4a',
      'attachment_type': type,
      'attachment_mime': 'audio/mp4',
      'attachment_size': 90000,
      'voice_duration_ms': duration,
      'voice_waveform': waveform,
    };

void main() {
  group('recording validation (mirrors the database checks)', () {
    const ok = Duration(seconds: 8);
    test('a normal recording passes', () {
      expect(
          validateVoiceNote(sizeBytes: 80000, duration: ok, mime: 'audio/mp4'),
          isNull);
      expect(
          validateVoiceNote(sizeBytes: 80000, duration: ok, mime: 'audio/webm'),
          isNull);
    });

    test('too short, too long, empty, too big, wrong type are refused', () {
      expect(
          validateVoiceNote(
              sizeBytes: 800,
              duration: const Duration(milliseconds: 400),
              mime: 'audio/mp4'),
          contains('at least 1 second'));
      expect(
          validateVoiceNote(
              sizeBytes: 800,
              duration: const Duration(minutes: 5, seconds: 3),
              mime: 'audio/mp4'),
          contains('5 minutes'));
      expect(validateVoiceNote(sizeBytes: 0, duration: ok, mime: 'audio/mp4'),
          contains('empty'));
      expect(
          validateVoiceNote(
              sizeBytes: VoiceNoteLimits.maxBytes + 1,
              duration: ok,
              mime: 'audio/mp4'),
          contains('10 MB'));
      expect(
          validateVoiceNote(sizeBytes: 800, duration: ok, mime: 'video/mp4'),
          contains('not supported'));
    });

    test('the limit itself (5:00, auto-stopped) is accepted', () {
      expect(
          validateVoiceNote(
              sizeBytes: 2000000,
              duration: VoiceNoteLimits.maxDuration,
              mime: 'audio/mp4'),
          isNull);
    });

    test('client limits match migration 011', () {
      final sql = File('supabase/migrations/011_voice_notes_and_meetings.sql')
          .readAsStringSync();
      expect(sql, contains('10485760')); // 10 MB bucket limit
      expect(sql, contains('300000')); // 5 minutes in ms
      for (final mime in VoiceNoteLimits.allowedMimes) {
        expect(sql, contains("'$mime'"), reason: mime);
      }
      expect(sql, contains("'${VoiceNoteLimits.bucket}'"));
    });
  });

  test('storage path: apartment/sender/voice_<message id>, so retries reuse it',
      () {
    final a = voiceNotePath(
        apartmentId: 'apt', userId: 'me', messageId: 'msg', extension: 'm4a');
    expect(a, 'apt/me/voice_msg.m4a');
    expect(
        voiceNotePath(
            apartmentId: 'apt',
            userId: 'me',
            messageId: 'msg',
            extension: 'm4a'),
        a);
    expect(VoiceNoteFormat.forPlatform(isWeb: false).mime, 'audio/mp4');
    expect(VoiceNoteFormat.forPlatform(isWeb: true).extension, 'webm');
  });

  group('waveform', () {
    test('dBFS levels map to 0..100', () {
      expect(levelFromDbfs(-160), 0);
      expect(levelFromDbfs(-50), 0);
      expect(levelFromDbfs(-25), 50);
      expect(levelFromDbfs(0), 100);
      expect(levelFromDbfs(3), 100);
      expect(levelFromDbfs(double.nan), 0);
    });

    test('downsampling keeps the loudest sample of each slice', () {
      final levels = [for (var i = 0; i < 480; i++) i % 10 == 0 ? 90 : 10];
      final bars = downsampleWaveform(levels);
      expect(bars, hasLength(VoiceNoteLimits.waveformBars));
      expect(bars.every((b) => b == 90), isTrue);
      expect(downsampleWaveform([5, 120, -4]), [5, 100, 0]); // short: kept, clamped
    });

    test('placeholder waveform is stable for the same message', () {
      expect(displayWaveform(null, 'x'), displayWaveform(null, 'x'));
      expect(displayWaveform([1, 2], 'x'), [1, 2]);
    });

    testWidgets('tapping the waveform seeks to that point', (tester) async {
      double? seekedTo;
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox(
            width: 200,
            child: WaveformView(
              bars: const [10, 50, 90, 50, 10],
              progress: 0.2,
              color: Colors.blue,
              onSeek: (f) => seekedTo = f,
            ),
          ),
        ),
      ));
      final box = tester.getRect(find.byType(WaveformView));
      await tester.tapAt(Offset(box.left + box.width * 0.75, box.center.dy));
      expect(seekedTo, closeTo(0.75, 0.02));
    });
  });

  test('durations read m:ss', () {
    expect(formatVoiceDuration(const Duration(seconds: 7)), '0:07');
    expect(formatVoiceDuration(const Duration(minutes: 1, seconds: 5)), '1:05');
    expect(formatVoiceDuration(const Duration(seconds: -3)), '0:00');
  });

  group('voice-note messages', () {
    test('parse duration and clamp the stored waveform', () {
      final m = ChatMessage.fromJson(_row());
      expect(m.isVoiceNote, isTrue);
      expect(m.voiceDurationMs, 12500);
      expect(m.voiceWaveform, [0, 40, 100, 100, 0]);
    });

    test('ordinary attachments and text messages are unaffected', () {
      final file = ChatMessage.fromJson(
          _row(type: 'file', duration: null, waveform: null));
      expect(file.isVoiceNote, isFalse);
      expect(file.voiceDurationMs, isNull);
      expect(file.voiceWaveform, isNull);
      final text = ChatMessage.fromJson({
        'id': 't',
        'apartment_id': 'a1',
        'user_id': 'u1',
        'message': 'hello',
        'created_at': '2026-12-05T10:00:00Z',
      });
      expect(text.isVoiceNote, isFalse);
      expect(text.message, 'hello');
    });

    test('copyWith keeps the voice fields (e.g. read receipts, edits)', () {
      final m = ChatMessage.fromJson(_row());
      final c = m.copyWith(message: '');
      expect(c.voiceDurationMs, 12500);
      expect(c.voiceWaveform, m.voiceWaveform);
    });
  });

  test('no camera is used for voice notes; the mic is asked on first record',
      () {
    final rec = File('lib/features/chat/voice/voice_recorder.dart')
        .readAsStringSync();
    expect(rec, isNot(contains('Permission.camera')));
    expect(rec, contains('Permission.microphone'));
    final chat =
        File('lib/features/chat/presentation/chat_screen.dart').readAsStringSync();
    expect(chat, contains('ensureMicrophonePermission'));
    // Not requested when the chat opens: only from the record action.
    expect(RegExp(r'initState\(\)[\s\S]{0,400}ensureMicrophonePermission')
        .hasMatch(chat), isFalse);
  });
}
