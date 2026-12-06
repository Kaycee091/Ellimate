import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:just_audio/just_audio.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/providers.dart';
import '../../../core/services/volume_boost.dart';
import '../../../shared/models/chat_message.dart';
import '../../../shared/widgets/volume_boost_chip.dart';
import '../data/chat_repository.dart';
import 'voice_note_cache.dart';
import 'voice_note_utils.dart';
import 'waveform_view.dart';

/// One player for the whole app: starting a voice note stops the previous
/// one, and playback continues while moving between pages (the mini player
/// in the main shell can pause or stop it).
final voiceNotePlayerProvider = ChangeNotifierProvider<VoiceNotePlayer>((ref) {
  final player = VoiceNotePlayer(
    ref.read(chatRepositoryProvider),
    kIsWeb ? null : ref.read(voiceNoteCacheProvider),
  );
  // The app-wide loudness setting (also used in calls).
  player.setBoost(ref.read(volumeBoostProvider));
  ref.listen<VolumeBoost>(volumeBoostProvider, (_, b) => player.setBoost(b));
  return player;
});

/// Android can raise voice-note loudness beyond the system maximum; other
/// platforms play at full volume.
bool get loudnessBoostSupported => !kIsWeb && Platform.isAndroid;

class VoiceNotePlayer extends ChangeNotifier {
  VoiceNotePlayer(this._repo, [this._cache]);

  final ChatRepository _repo;
  final VoiceNoteCache? _cache;
  final Map<String, Future<Uint8List>> _downloads = {};
  AudioPlayer? _player;
  final List<StreamSubscription<dynamic>> _subs = [];
  final Map<String, ({String url, DateTime until})> _urls = {};

  String? currentId;
  String? currentSender;
  bool loading = false;
  bool playing = false;
  bool completed = false;
  Duration position = Duration.zero;
  Duration? duration;
  String? error;
  bool _disposed = false;

  bool isCurrent(String messageId) => currentId == messageId;

  VolumeBoost boost = VolumeBoost.defaultBoost;
  AndroidLoudnessEnhancer? _enhancer;

  /// Applies the loudness setting now (also to a note that is playing).
  Future<void> setBoost(VolumeBoost value) async {
    boost = value;
    _changed();
    await _applyBoost();
  }

  Future<void> _applyBoost() async {
    final e = _enhancer;
    if (e == null) return;
    try {
      await e.setTargetGain(boost.playbackGainDb);
      await e.setEnabled(boost.playbackGainDb > 0);
    } catch (_) {
      // The phone has no loudness effect: notes still play at full volume.
    }
  }

  AudioPlayer get _p {
    final existing = _player;
    if (existing != null) return existing;
    AudioPipeline? pipeline;
    if (loudnessBoostSupported) {
      final e = _enhancer = AndroidLoudnessEnhancer();
      pipeline = AudioPipeline(androidAudioEffects: [e]);
    }
    final p = AudioPlayer(audioPipeline: pipeline);
    // Always at full player volume; the boost goes on top of it.
    unawaited(p.setVolume(1.0));
    unawaited(_applyBoost());
    _subs.add(p.positionStream.listen((d) {
      position = d;
      _changed();
    }));
    _subs.add(p.durationStream.listen((d) {
      if (d != null) duration = d;
      _changed();
    }));
    _subs.add(p.playerStateStream.listen((s) {
      completed = s.processingState == ProcessingState.completed;
      playing = s.playing && !completed;
      loading = s.processingState == ProcessingState.loading ||
          s.processingState == ProcessingState.buffering;
      _changed();
    }));
    return _player = p;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// The voice note on the phone: cached from an earlier play (or recorded
  /// here), otherwise downloaded once now. Null when it cannot be kept.
  Future<File?> _localCopy(String path) async {
    final cache = _cache;
    if (cache == null) return null;
    final cached = await cache.get(path);
    if (cached != null) return cached;
    try {
      // One download at a time per note, even when tapped repeatedly.
      final pending = _downloads[path] ??= _repo.downloadVoiceNote(path);
      final bytes = await pending;
      await cache.put(path, bytes);
      return cache.get(path);
    } catch (_) {
      return null;
    } finally {
      _downloads.remove(path);
    }
  }

  Future<String> _urlFor(String path) async {
    final cached = _urls[path];
    if (cached != null && cached.until.isAfter(DateTime.now())) return cached.url;
    final url = await _repo.getVoiceNoteUrl(path);
    _urls[path] = (url: url, until: DateTime.now().add(const Duration(minutes: 9)));
    return url;
  }

  /// Play, pause, resume, or replay once finished.
  Future<void> toggle(ChatMessage m) async {
    final path = m.attachmentPath;
    if (path == null || path.isEmpty) return;
    error = null;
    try {
      if (currentId == m.id && _player?.audioSource != null) {
        if (playing) {
          await _p.pause();
        } else {
          if (completed) await _p.seek(Duration.zero);
          unawaited(_p.play());
        }
        return;
      }
      await _p.stop();
      currentId = m.id;
      currentSender = m.senderName;
      position = Duration.zero;
      duration = m.voiceDurationMs != null
          ? Duration(milliseconds: m.voiceDurationMs!)
          : null;
      loading = true;
      _changed();
      final local = await _localCopy(path);
      // Another voice note was started while this one downloaded.
      if (currentId != m.id) return;
      if (local != null) {
        await _p.setFilePath(local.path);
      } else {
        // No file cache (web) or the download failed: stream it.
        try {
          await _p.setUrl(await _urlFor(path));
        } catch (_) {
          // The link may have expired in the meantime: one fresh try
          _urls.remove(path);
          await _p.setUrl(await _urlFor(path));
        }
      }
      if (currentId != m.id) return;
      unawaited(_p.play());
    } catch (e) {
      loading = false;
      playing = false;
      error = 'Could not play this voice note.';
      _changed();
    }
  }

  Future<void> seekFraction(String messageId, double f) async {
    if (currentId != messageId) return;
    final d = duration;
    if (d == null) return;
    await _p.seek(Duration(milliseconds: (d.inMilliseconds * f).round()));
  }

  Future<void> pause() async => _player?.pause();

  Future<void> stop() async {
    await _player?.stop();
    currentId = null;
    currentSender = null;
    position = Duration.zero;
    playing = false;
    completed = false;
    _changed();
  }

  /// A voice note removed for everyone (or for me) stops playing.
  Future<void> forget(String messageId) async {
    if (currentId == messageId) await stop();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }
}

/// The player inside a chat bubble.
class VoiceNoteBubble extends ConsumerWidget {
  const VoiceNoteBubble({super.key, required this.message, required this.isMine});
  final ChatMessage message;
  final bool isMine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(voiceNotePlayerProvider);
    final current = player.isCurrent(message.id);
    final total = Duration(milliseconds: message.voiceDurationMs ?? 0);
    final known = current && (player.duration?.inMilliseconds ?? 0) > 0
        ? player.duration!
        : total;
    final progress = current && known.inMilliseconds > 0
        ? player.position.inMilliseconds / known.inMilliseconds
        : 0.0;
    final playing = current && player.playing;
    final loading = current && player.loading && !player.playing;
    final color = isMine ? AppColors.white : AppColors.primaryNavy;
    final sending = message.isPending;

    return SizedBox(
      width: 230,
      child: Row(
        children: [
          SizedBox(
            width: 40,
            height: 40,
            child: loading
                ? Padding(
                    padding: const EdgeInsets.all(10),
                    child: CircularProgressIndicator(strokeWidth: 2, color: color),
                  )
                : IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: playing
                        ? 'Pause voice note'
                        : (current && player.completed ? 'Replay voice note' : 'Play voice note'),
                    onPressed: sending
                        ? null
                        : () => ref.read(voiceNotePlayerProvider).toggle(message),
                    icon: Icon(
                      playing
                          ? Icons.pause_circle_filled_rounded
                          : (current && player.completed
                              ? Icons.replay_circle_filled_rounded
                              : Icons.play_circle_fill_rounded),
                      size: 36,
                      color: color,
                    ),
                  ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                WaveformView(
                  bars: displayWaveform(message.voiceWaveform, message.id),
                  progress: progress,
                  color: color,
                  height: 26,
                  onSeek: current
                      ? (f) => ref.read(voiceNotePlayerProvider).seekFraction(message.id, f)
                      : null,
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Icon(Icons.mic_rounded, size: 12, color: color.withValues(alpha: 0.8)),
                    const SizedBox(width: 2),
                    Text(
                      current && (player.playing || player.position > Duration.zero)
                          ? formatVoiceDuration(player.position)
                          : formatVoiceDuration(total),
                      style: AppTypography.caption.copyWith(color: color.withValues(alpha: 0.85)),
                    ),
                    if (current && loudnessBoostSupported) ...[
                      const Spacer(),
                      VolumeBoostChip(color: color),
                    ],
                  ],
                ),
                if (current && player.error != null)
                  Text(player.error!,
                      style: AppTypography.caption.copyWith(color: AppColors.error)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown above the bottom navigation while a voice note plays elsewhere.
class VoiceNoteMiniPlayer extends ConsumerWidget {
  const VoiceNoteMiniPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(voiceNotePlayerProvider);
    final location = GoRouterState.of(context).matchedLocation;
    if (player.currentId == null || location.startsWith('/chat')) {
      return const SizedBox.shrink();
    }
    if (!player.playing && !player.loading) return const SizedBox.shrink();
    return Material(
      color: AppColors.primaryNavy,
      child: InkWell(
        onTap: () => context.go('/chat'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              const Icon(Icons.graphic_eq_rounded, color: AppColors.white, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Voice note${player.currentSender != null ? ' from ${player.currentSender}' : ''} · '
                  '${formatVoiceDuration(player.position)}',
                  style: AppTypography.small.copyWith(color: AppColors.white),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (loudnessBoostSupported)
                const VolumeBoostChip(color: AppColors.white),
              IconButton(
                tooltip: 'Pause voice note',
                onPressed: () => ref.read(voiceNotePlayerProvider).pause(),
                icon: const Icon(Icons.pause_rounded, color: AppColors.white),
              ),
              IconButton(
                tooltip: 'Stop voice note',
                onPressed: () => ref.read(voiceNotePlayerProvider).stop(),
                icon: const Icon(Icons.close_rounded, color: AppColors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
