import 'package:flutter/material.dart';

/// Bars 0..100, the first [progress] (0..1) of them drawn in [color], the
/// rest faded. Tapping/dragging reports a position 0..1 to [onSeek].
class WaveformView extends StatelessWidget {
  const WaveformView({
    super.key,
    required this.bars,
    required this.progress,
    required this.color,
    this.height = 32,
    this.onSeek,
  });

  final List<int> bars;
  final double progress;
  final Color color;
  final double height;
  final ValueChanged<double>? onSeek;

  @override
  Widget build(BuildContext context) {
    final painter = CustomPaint(
      size: Size.fromHeight(height),
      painter: _WaveformPainter(bars, progress.clamp(0, 1), color),
    );
    if (onSeek == null) return SizedBox(height: height, child: painter);
    return LayoutBuilder(
      builder: (context, box) {
        void seek(Offset p) => onSeek!((p.dx / box.maxWidth).clamp(0.0, 1.0));
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => seek(d.localPosition),
          onHorizontalDragUpdate: (d) => seek(d.localPosition),
          child: SizedBox(height: height, child: painter),
        );
      },
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter(this.bars, this.progress, this.color);
  final List<int> bars;
  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty || size.width <= 0) return;
    final n = bars.length;
    final slot = size.width / n;
    final w = (slot * 0.6).clamp(1.5, 4.0);
    final played = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = w;
    final rest = Paint()
      ..color = color.withValues(alpha: 0.3)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = w;
    final mid = size.height / 2;
    for (var i = 0; i < n; i++) {
      final h = (bars[i].clamp(4, 100) / 100) * (size.height - w);
      final x = slot * i + slot / 2;
      canvas.drawLine(Offset(x, mid - h / 2), Offset(x, mid + h / 2),
          (i + 0.5) / n <= progress ? played : rest);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter old) =>
      old.progress != progress || old.bars != bars || old.color != color;
}
