import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Playback volume of roommates' voices in meetings (voice and video), in
/// percent of normal: 100 = unchanged, 200 = twice the amplitude (+6 dB).
/// Local to this phone: other people's microphones and what this phone
/// sends are never changed.
///
/// How it is applied: every received (remote) audio track gets a gain in
/// WebRTC's receive pipeline (flutter_webrtc `Helper.setVolume` →
/// org.webrtc.AudioTrack.setVolume on Android, RTCAudioSource.volume on
/// iOS; libwebrtc multiplies that stream's decoded samples by the gain,
/// saturating instead of wrapping, before it is mixed and played on the
/// speaker, earpiece or headset). The microphone track is never touched,
/// and the phone's own media/call volume is left to the user.
const meetingVolumeMin = 100;
const meetingVolumeMax = 200;
const meetingVolumeStep = 10;
const meetingVolumeDefault = 100;
const meetingVolumePrefKey = 'meeting_volume_percent';

/// [percent] snapped to the slider's steps and kept within 100–200.
int clampMeetingVolume(num percent) {
  final snapped = (percent / meetingVolumeStep).round() * meetingVolumeStep;
  return snapped.clamp(meetingVolumeMin, meetingVolumeMax).toInt();
}

/// The amplitude factor for [percent] (1.0–2.0).
double meetingGain(int percent) => clampMeetingVolume(percent) / 100.0;

/// In decibels, for display ("+6 dB" at 200 %).
double meetingGainDb(int percent) => 20 * math.log(meetingGain(percent)) / math.ln10;

final meetingVolumeProvider =
    NotifierProvider<MeetingVolumeNotifier, int>(MeetingVolumeNotifier.new);

class MeetingVolumeNotifier extends Notifier<int> {
  bool _changedByUser = false;

  @override
  int build() {
    _load();
    return meetingVolumeDefault;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getInt(meetingVolumePrefKey);
      if (saved != null && !_changedByUser) state = clampMeetingVolume(saved);
    } catch (_) {
      // Storage unavailable: stay at normal volume.
    }
  }

  Future<void> set(num percent) async {
    _changedByUser = true;
    final v = clampMeetingVolume(percent);
    if (v == state) return;
    state = v;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(meetingVolumePrefKey, v);
    } catch (_) {}
  }

  Future<void> reset() => set(meetingVolumeDefault);
}

/// Gains between [from] and [to] in [steps] even steps, ending exactly on
/// [to] (so a change is heard as a short fade, not a jump).
List<double> gainRamp(double from, double to, {int steps = 6}) {
  if (steps <= 1 || (from - to).abs() < 1e-9) return [to];
  return [
    for (var i = 1; i <= steps; i++)
      i == steps ? to : from + (to - from) * i / steps,
  ];
}

/// Sets one received track's gain (absolute, never multiplied).
typedef ApplyTrackGain = Future<void> Function(Object track, double gain);

/// Keeps every received audio track of a meeting at the chosen gain.
///
/// * The gain is ABSOLUTE per track, so re-applying it (reconnects, the
///   same track reported twice) can never stack.
/// * A new or re-created track (new id) gets the gain as soon as it is
///   subscribed; tracks that went away are forgotten.
/// * Changes fade in over [stepDelay] × steps instead of jumping.
class RemoteGainController {
  RemoteGainController({
    required this.apply,
    this.stepDelay = const Duration(milliseconds: 40),
    this.steps = 6,
  });

  final ApplyTrackGain apply;
  final Duration stepDelay;
  final int steps;

  final Map<String, Object> _tracks = {};
  final Map<String, double> _applied = {};
  double _target = 1.0;
  Timer? _ramp;
  bool _disposed = false;

  double get target => _target;

  /// The gain last set on each track (for tests and diagnostics).
  Map<String, double> get applied => Map.unmodifiable(_applied);

  /// A received audio track appeared (first subscription or re-created
  /// after a reconnect). Native tracks start at 1.0.
  void attach(String id, Object track) {
    if (_disposed) return;
    final known = _tracks.containsKey(id);
    _tracks[id] = track;
    if (!known) _applied[id] = 1.0;
    if ((_applied[id]! - _target).abs() < 1e-9) return;
    _startRamp();
  }

  void detach(String id) {
    _tracks.remove(id);
    _applied.remove(id);
  }

  /// The call ended: forget every track (the target is kept for the next
  /// connection).
  void detachAll() {
    _ramp?.cancel();
    _tracks.clear();
    _applied.clear();
  }

  /// Fade every track to [gain].
  void setTarget(double gain) {
    if (_disposed) return;
    _target = gain;
    _startRamp();
  }

  void _startRamp() {
    _ramp?.cancel();
    final plans = <String, List<double>>{
      for (final id in _tracks.keys)
        if ((_applied[id]! - _target).abs() >= 1e-9)
          id: gainRamp(_applied[id]!, _target, steps: steps),
    };
    if (plans.isEmpty) return;
    var step = 0;
    void tick() {
      if (_disposed) return;
      for (final e in plans.entries) {
        final track = _tracks[e.key];
        if (track == null) continue; // detached meanwhile
        final g = e.value[step.clamp(0, e.value.length - 1)];
        _applied[e.key] = g;
        unawaited(apply(track, g).catchError((_) {}));
      }
      step++;
    }

    tick();
    if (plans.values.every((p) => p.length <= 1)) return;
    _ramp = Timer.periodic(stepDelay, (t) {
      tick();
      if (step >= steps) t.cancel();
    });
  }

  void dispose() {
    _disposed = true;
    _ramp?.cancel();
    _tracks.clear();
    _applied.clear();
  }
}
