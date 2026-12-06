import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How much louder than normal voice notes play, kept on this phone.
/// (Meetings have their own 100–200 % setting: meeting_volume.dart.)
enum VolumeBoost {
  normal('Normal', 0),
  high('High', 6),
  max('Max', 10);

  const VolumeBoost(this.label, this.playbackGainDb);

  final String label;

  /// Extra loudness for voice notes on Android (LoudnessEnhancer, in dB;
  /// it limits peaks itself, so loud notes do not clip).
  final double playbackGainDb;

  VolumeBoost get next => values[(index + 1) % values.length];

  static VolumeBoost fromName(String? name) => values.firstWhere(
        (v) => v.name == name,
        orElse: () => defaultBoost,
      );

  static const defaultBoost = VolumeBoost.high;
}

const volumeBoostPrefKey = 'volume_boost';

final volumeBoostProvider =
    NotifierProvider<VolumeBoostNotifier, VolumeBoost>(VolumeBoostNotifier.new);

class VolumeBoostNotifier extends Notifier<VolumeBoost> {
  @override
  VolumeBoost build() {
    _load();
    return VolumeBoost.defaultBoost;
  }

  bool _changedByUser = false;

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(volumeBoostPrefKey);
      if (saved != null && !_changedByUser) state = VolumeBoost.fromName(saved);
    } catch (_) {
      // Keep the default when storage is unavailable.
    }
  }

  Future<void> set(VolumeBoost boost) async {
    _changedByUser = true;
    state = boost;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(volumeBoostPrefKey, boost.name);
    } catch (_) {}
  }
}
