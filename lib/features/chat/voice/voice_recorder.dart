import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/device_permission.dart';
import 'voice_note_utils.dart';
import 'waveform_view.dart';

enum VoiceRecorderPhase { idle, recording, preview }

/// A finished recording waiting to be sent or deleted.
class RecordedVoiceNote {
  const RecordedVoiceNote({
    required this.bytes,
    required this.format,
    required this.duration,
    required this.waveform,
    required this.source,
  });
  final Uint8List bytes;
  final VoiceNoteFormat format;
  final Duration duration;
  final List<int> waveform;

  /// File path (phone) or blob URL (web) for the preview player.
  final String source;
}

/// Records one voice note at a time: start, lock, stop to preview, play
/// the preview, cancel or delete. Nothing is uploaded until "send".
class VoiceRecorderController extends ChangeNotifier {
  VoiceRecorderController({AudioRecorder? recorder}) : _recorderOverride = recorder;

  final AudioRecorder? _recorderOverride;
  AudioRecorder? _recorder;
  AudioPlayer? _previewPlayer;
  StreamSubscription<Amplitude>? _ampSub;
  StreamSubscription<PlayerState>? _previewSub;
  Timer? _ticker;
  final _format = VoiceNoteFormat.forPlatform(isWeb: kIsWeb);

  VoiceRecorderPhase phase = VoiceRecorderPhase.idle;

  /// Hands-free: recording continues after the finger is lifted.
  bool locked = false;
  Duration elapsed = Duration.zero;
  final List<int> levels = [];
  RecordedVoiceNote? recorded;
  bool previewPlaying = false;
  String? error;

  DateTime? _startedAt;
  bool _busy = false;
  bool _disposed = false;

  AudioRecorder get _rec => _recorder ??= _recorderOverride ?? AudioRecorder();

  bool get isRecording => phase == VoiceRecorderPhase.recording;
  bool get isPreview => phase == VoiceRecorderPhase.preview;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// Starts recording; returns false (with [error] set) if it could not.
  /// The microphone permission must already be granted (see
  /// [ensureMicrophonePermission]).
  Future<bool> start({bool lockedMode = false}) async {
    if (_busy || phase != VoiceRecorderPhase.idle) return false;
    _busy = true;
    error = null;
    try {
      if (!await _rec.hasPermission()) {
        error = 'Microphone access is needed to record voice notes.';
        _changed();
        return false;
      }
      final config = RecordConfig(
        encoder: kIsWeb ? AudioEncoder.opus : AudioEncoder.aacLc,
        bitRate: VoiceNoteLimits.bitRate,
        sampleRate: VoiceNoteLimits.sampleRate,
        numChannels: 1,
        // Phone's own speech clean-up, where the device has it.
        autoGain: true,
        noiseSuppress: true,
      );
      var path = '';
      if (!kIsWeb) {
        final dir = await getTemporaryDirectory();
        path = '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.${_format.extension}';
      }
      await _rec.start(config, path: path);
      levels.clear();
      elapsed = Duration.zero;
      locked = lockedMode;
      _startedAt = DateTime.now();
      phase = VoiceRecorderPhase.recording;
      _ampSub = _rec
          .onAmplitudeChanged(const Duration(milliseconds: 100))
          .listen((a) => levels.add(levelFromDbfs(a.current)));
      _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) {
        elapsed = DateTime.now().difference(_startedAt!);
        if (elapsed >= VoiceNoteLimits.maxDuration) {
          stop(); // limit reached: keep it for preview
        }
        _changed();
      });
      _changed();
      return true;
    } catch (e) {
      error = 'Could not start recording. Please try again.';
      await _resetRecording();
      _changed();
      return false;
    } finally {
      _busy = false;
    }
  }

  void lock() {
    if (!isRecording || locked) return;
    locked = true;
    _changed();
  }

  /// Stops and keeps the recording for preview. Too-short recordings are
  /// dropped with a hint.
  Future<void> stop() async {
    if (!isRecording || _busy) return;
    _busy = true;
    try {
      final duration = DateTime.now().difference(_startedAt!);
      await _stopTimers();
      final source = await _rec.stop();
      if (source == null || source.isEmpty) {
        error = 'Nothing was recorded. Please try again.';
        await _resetRecording();
        return;
      }
      if (duration < VoiceNoteLimits.minDuration) {
        error = 'Hold a little longer: voice notes must be at least 1 second.';
        await _resetRecording();
        return;
      }
      final bytes = await XFile(source).readAsBytes();
      final capped = duration > VoiceNoteLimits.maxDuration
          ? VoiceNoteLimits.maxDuration
          : duration;
      recorded = RecordedVoiceNote(
        bytes: bytes,
        format: _format,
        duration: capped,
        waveform: downsampleWaveform(List.of(levels)),
        source: source,
      );
      elapsed = capped;
      phase = VoiceRecorderPhase.preview;
    } catch (e) {
      error = 'Recording failed. Please try again.';
      await _resetRecording();
    } finally {
      _busy = false;
      _changed();
    }
  }

  /// Throws the recording away (while recording or in preview).
  Future<void> cancel() async {
    await _stopTimers();
    try {
      if (isRecording) await _rec.cancel();
    } catch (_) {}
    await _resetRecording();
    _changed();
  }

  Future<void> togglePreview() async {
    final note = recorded;
    if (note == null) return;
    try {
      final player = _previewPlayer ??= AudioPlayer();
      _previewSub ??= player.playerStateStream.listen((s) {
        final done = s.processingState == ProcessingState.completed;
        previewPlaying = s.playing && !done;
        if (done) {
          player.pause();
          player.seek(Duration.zero);
        }
        _changed();
      });
      if (player.playing) {
        await player.pause();
        return;
      }
      if (player.audioSource == null) {
        if (kIsWeb) {
          await player.setUrl(note.source);
        } else {
          await player.setFilePath(note.source);
        }
      }
      await player.play();
    } catch (_) {
      error = 'Could not play the recording.';
      _changed();
    }
  }

  /// Hands the recording over for sending and resets the recorder.
  Future<RecordedVoiceNote?> takeForSending() async {
    final note = recorded;
    await _stopPreview();
    phase = VoiceRecorderPhase.idle;
    recorded = null;
    locked = false;
    elapsed = Duration.zero;
    _changed();
    return note;
  }

  /// The app went to the background or a call came in: keep what was
  /// recorded so far as a preview instead of losing it.
  Future<void> interrupt() async {
    if (isRecording) await stop();
    if (previewPlaying) await _previewPlayer?.pause();
  }

  void clearError() {
    if (error == null) return;
    error = null;
    _changed();
  }

  Future<void> _stopTimers() async {
    _ticker?.cancel();
    _ticker = null;
    await _ampSub?.cancel();
    _ampSub = null;
  }

  Future<void> _stopPreview() async {
    await _previewSub?.cancel();
    _previewSub = null;
    final p = _previewPlayer;
    _previewPlayer = null;
    previewPlaying = false;
    try {
      await p?.dispose();
    } catch (_) {}
  }

  Future<void> _resetRecording() async {
    await _stopPreview();
    phase = VoiceRecorderPhase.idle;
    recorded = null;
    locked = false;
    elapsed = Duration.zero;
    levels.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _ampSub?.cancel();
    _previewSub?.cancel();
    _previewPlayer?.dispose();
    final rec = _recorder;
    if (rec != null) {
      rec.isRecording().then((r) => r ? rec.cancel() : null).catchError((_) {});
      rec.dispose();
    }
    super.dispose();
  }
}

/// Asks for the microphone only when someone first tries to record, after
/// saying why. Returns true when recording may start now.
Future<bool> ensureMicrophonePermission(BuildContext context,
        {String purpose = 'record voice notes',
        String withoutIt = 'Chat keeps working without it.'}) =>
    ensureDevicePermission(
      context,
      permission: Permission.microphone,
      name: 'microphone',
      icon: Icons.mic_none_rounded,
      purpose: purpose,
      withoutIt: withoutIt,
    );

/// What replaces the text field while recording or previewing.
class VoiceRecorderStrip extends StatelessWidget {
  const VoiceRecorderStrip({super.key, required this.controller});
  final VoiceRecorderController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c.isRecording) {
      return Row(
        children: [
          IconButton(
            tooltip: 'Cancel recording',
            onPressed: c.cancel,
            icon: const Icon(Icons.delete_outline_rounded, color: AppColors.error),
          ),
          const _RecordingDot(),
          const SizedBox(width: 6),
          Semantics(
            liveRegion: true,
            label: 'Recording ${formatVoiceDuration(c.elapsed)}',
            child: Text(formatVoiceDuration(c.elapsed),
                style: AppTypography.bodySemiBold.copyWith(color: AppColors.error)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: c.locked
                ? WaveformView(
                    bars: c.levels.length > 40
                        ? c.levels.sublist(c.levels.length - 40)
                        : c.levels,
                    progress: 1,
                    height: 28,
                    color: AppColors.primaryCoral,
                  )
                : Text(
                    '◀ slide to cancel · ▲ slide up to lock',
                    style: AppTypography.caption,
                    overflow: TextOverflow.ellipsis,
                  ),
          ),
        ],
      );
    }
    final note = c.recorded;
    if (c.isPreview && note != null) {
      return Row(
        children: [
          IconButton(
            tooltip: 'Delete recording',
            onPressed: c.cancel,
            icon: const Icon(Icons.delete_outline_rounded, color: AppColors.error),
          ),
          IconButton(
            tooltip: c.previewPlaying ? 'Pause preview' : 'Play preview',
            onPressed: c.togglePreview,
            icon: Icon(
              c.previewPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: AppColors.primaryNavy,
            ),
          ),
          Expanded(
            child: WaveformView(
              bars: note.waveform,
              progress: 1,
              height: 28,
              color: AppColors.primaryNavy,
            ),
          ),
          const SizedBox(width: 8),
          Text(formatVoiceDuration(note.duration), style: AppTypography.small),
        ],
      );
    }
    return const SizedBox.shrink();
  }
}

class _RecordingDot extends StatefulWidget {
  const _RecordingDot();

  @override
  State<_RecordingDot> createState() => _RecordingDotState();
}

class _RecordingDotState extends State<_RecordingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween(begin: 0.3, end: 1.0).animate(_a),
        child: const Icon(Icons.fiber_manual_record, color: AppColors.error, size: 14),
      );
}
