import 'dart:math' as math;

/// Limits enforced again by the database (migration 011).
class VoiceNoteLimits {
  VoiceNoteLimits._();

  static const Duration maxDuration = Duration(minutes: 5);
  static const Duration minDuration = Duration(seconds: 1);
  static const int maxBytes = 10 * 1024 * 1024;
  static const int waveformBars = 48;
  static const String bucket = 'voice-notes';

  /// Encoder settings: AAC-LC mono at 32 kbps / 24 kHz is clear for speech
  /// and half the size of music-quality 64 kbps, so voice notes upload and
  /// download twice as fast (5 minutes ≈ 1.2 MB).
  static const int bitRate = 32000;
  static const int sampleRate = 24000;

  static const Set<String> allowedMimes = {
    'audio/mp4',
    'audio/m4a',
    'audio/x-m4a',
    'audio/aac',
    'audio/ogg',
    'audio/opus',
    'audio/webm',
    'audio/wav',
  };
}

/// How recordings are encoded: AAC in an M4A file on phones (plays
/// everywhere), Opus in WebM in browsers (what they can record).
class VoiceNoteFormat {
  const VoiceNoteFormat({required this.extension, required this.mime});
  final String extension;
  final String mime;

  static const phone = VoiceNoteFormat(extension: 'm4a', mime: 'audio/mp4');
  static const web = VoiceNoteFormat(extension: 'webm', mime: 'audio/webm');

  static VoiceNoteFormat forPlatform({required bool isWeb}) =>
      isWeb ? web : phone;
}

/// Problem with a recording before it is sent, or null when it is fine.
String? validateVoiceNote({
  required int sizeBytes,
  required Duration duration,
  required String mime,
}) {
  if (duration < VoiceNoteLimits.minDuration) {
    return 'Hold a little longer: voice notes must be at least 1 second.';
  }
  if (duration > VoiceNoteLimits.maxDuration + const Duration(seconds: 1)) {
    return 'Voice notes can be up to 5 minutes long.';
  }
  if (sizeBytes <= 0) return 'The recording is empty. Please try again.';
  if (sizeBytes > VoiceNoteLimits.maxBytes) {
    return 'The recording is too large (10 MB at most).';
  }
  if (!VoiceNoteLimits.allowedMimes.contains(mime)) {
    return 'This recording format is not supported.';
  }
  return null;
}

/// Storage path: apartment/sender/voice_(message id).(ext). Using the
/// message id means a retried upload reuses the same file and the database
/// accepts only one message per file.
String voiceNotePath({
  required String apartmentId,
  required String userId,
  required String messageId,
  required String extension,
}) =>
    '$apartmentId/$userId/voice_$messageId.$extension';

/// Microphone level in dBFS (-160..0) to a bar height 0..100.
/// Anything quieter than -50 dB counts as silence.
int levelFromDbfs(double dbfs) {
  if (dbfs.isNaN || dbfs <= -50) return 0;
  if (dbfs >= 0) return 100;
  return ((dbfs + 50) / 50 * 100).round().clamp(0, 100);
}

/// Shrinks the levels sampled while recording to [bars] bars (each bar is
/// the loudest sample of its slice). Short recordings keep their samples.
List<int> downsampleWaveform(List<int> levels,
    {int bars = VoiceNoteLimits.waveformBars}) {
  final clean = [for (final l in levels) l.clamp(0, 100)];
  if (clean.length <= bars) return clean;
  final out = <int>[];
  for (var i = 0; i < bars; i++) {
    final start = (i * clean.length / bars).floor();
    final end = math.max(start + 1, ((i + 1) * clean.length / bars).floor());
    out.add(clean.sublist(start, math.min(end, clean.length)).reduce(math.max));
  }
  return out;
}

/// Bars to draw for a message: its stored waveform, or a gentle placeholder
/// (same for every render of the same message) when there is none.
List<int> displayWaveform(List<int>? stored, String seed,
    {int bars = VoiceNoteLimits.waveformBars}) {
  if (stored != null && stored.isNotEmpty) return stored;
  final rnd = math.Random(seed.hashCode);
  return [for (var i = 0; i < bars; i++) 20 + rnd.nextInt(45)];
}

/// 0:07, 1:05, 12:30
String formatVoiceDuration(Duration d) {
  final total = d.inSeconds < 0 ? 0 : d.inSeconds;
  final m = total ~/ 60;
  final s = total % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}
