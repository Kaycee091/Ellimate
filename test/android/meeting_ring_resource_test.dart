import 'dart:io';
import 'dart:typed_data';

import 'package:ellimate/core/constants/app_constants.dart';
import 'package:ellimate/core/services/notification_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const wavPath = 'android/app/src/main/res/raw/meeting_ring.wav';

  test('the ring is a short, valid PCM WAV (noticeable, not prolonged)', () {
    final f = File(wavPath);
    expect(f.existsSync(), isTrue);
    final b = ByteData.sublistView(f.readAsBytesSync());
    String tag(int o) => String.fromCharCodes(f.readAsBytesSync().sublist(o, o + 4));
    expect(tag(0), 'RIFF');
    expect(tag(8), 'WAVE');
    expect(b.getUint16(20, Endian.little), 1, reason: 'PCM');
    final rate = b.getUint32(24, Endian.little);
    final bytesPerSec = b.getUint32(28, Endian.little);
    final dataLen = b.getUint32(40, Endian.little);
    expect(rate, greaterThanOrEqualTo(16000));
    final seconds = dataLen / bytesPerSec;
    expect(seconds, inInclusiveRange(2.0, 6.0));
    // Not full scale: audible but not harsh.
    var peak = 0;
    for (var o = 44; o + 1 < b.lengthInBytes; o += 2) {
      final v = b.getInt16(o, Endian.little).abs();
      if (v > peak) peak = v;
    }
    expect(peak, inInclusiveRange(8000, 30000));
  });

  test('resource shrinking keeps the ring', () {
    final keep = File('android/app/src/main/res/raw/keep.xml').readAsStringSync();
    expect(keep, contains('@raw/meeting_ring'));
  });

  test('app and send-push agree on channel and sound names', () {
    final ts = File('supabase/functions/send-push/fcm_message.ts').readAsStringSync();
    expect(AppConstants.meetingStartNotificationChannelId, 'meeting_start_channel');
    expect(ts, contains('"${AppConstants.meetingStartNotificationChannelId}"'));
    expect(NotificationService.meetingRingSound, 'meeting_ring');
    expect(ts, contains('"${NotificationService.meetingRingSound}"'));
  });
}
