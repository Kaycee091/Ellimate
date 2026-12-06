import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/theme/app_typography.dart';
import '../../core/services/volume_boost.dart';

/// Small "louder" control for voice notes: tap to go Normal → High → Max.
class VolumeBoostChip extends ConsumerWidget {
  const VolumeBoostChip({super.key, required this.color});
  final Color color;

  static IconData iconFor(VolumeBoost b) => switch (b) {
        VolumeBoost.normal => Icons.volume_down_rounded,
        VolumeBoost.high => Icons.volume_up_rounded,
        VolumeBoost.max => Icons.campaign_rounded,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final boost = ref.watch(volumeBoostProvider);
    return Semantics(
      button: true,
      label: 'Volume ${boost.label}. Tap to change.',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => ref.read(volumeBoostProvider.notifier).set(boost.next),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(iconFor(boost), size: 14, color: color),
              const SizedBox(width: 2),
              Text(boost.label,
                  style: AppTypography.caption.copyWith(color: color)),
            ],
          ),
        ),
      ),
    );
  }
}
