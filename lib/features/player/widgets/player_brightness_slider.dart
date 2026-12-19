import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Left-side vertical brightness control matching the reference player UI:
/// - Sun icon (`Icons.light_mode_outlined`) on top
/// - Vertical capsule bar below (6px wide, 110px tall, white fill from bottom)
/// - Supports vertical drag and tap-to-set
class PlayerBrightnessSlider extends StatelessWidget {
  const PlayerBrightnessSlider({
    super.key,
    required this.brightness,
    required this.onChanged,
  });

  /// Current brightness in `0.0 .. 1.0`.
  final double brightness;
  final ValueChanged<double> onChanged;

  static const double _barHeight = 112.0;
  static const double _barWidth = 6.0;

  void _updateFromLocalDy(double dy) {
    final fraction = 1.0 - (dy / _barHeight).clamp(0.0, 1.0);
    onChanged(fraction.clamp(0.02, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final cutout = math.max(mq.padding.left, mq.padding.right);
    final clamped = brightness.clamp(0.0, 1.0);

    return Positioned(
      left: 20 + cutout,
      top: 0,
      bottom: 48,
      child: Center(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragUpdate: (details) {
            final delta = -details.primaryDelta! / _barHeight;
            onChanged((brightness + delta).clamp(0.02, 1.0));
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.wb_sunny_outlined,
                  color: Colors.white,
                  size: 24,
                ),
                const SizedBox(height: 12),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (d) => _updateFromLocalDy(d.localPosition.dy),
                  child: SizedBox(
                    width: 24,
                    height: _barHeight,
                    child: Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(_barWidth / 2),
                        child: SizedBox(
                          width: _barWidth,
                          height: _barHeight,
                          child: Stack(
                            alignment: Alignment.bottomCenter,
                            children: [
                              Container(
                                width: _barWidth,
                                height: _barHeight,
                                color: Colors.white24,
                              ),
                              FractionallySizedBox(
                                heightFactor: clamped,
                                child: Container(
                                  width: _barWidth,
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(
                                      _barWidth / 2,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
