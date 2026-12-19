import 'package:flutter/material.dart';

/// Stepped playback speed selector matching `media_1794066168062_e143106e.webp`
/// in pure crisp white (`#FFFFFF`).
///
/// Displays a thick capsule bar split at the active stop by a vertical white
/// indicator bar, with 5 discrete stops: `0.5x`, `0.75x`, `1x` ("Normal"),
/// `1.25x`, `1.5x`.
class PlayerSpeedSheet extends StatefulWidget {
  const PlayerSpeedSheet({
    super.key,
    required this.initialSpeed,
    required this.onSpeedChanged,
  });

  final double initialSpeed;
  final ValueChanged<double> onSpeedChanged;

  static const List<double> speeds = [0.5, 0.75, 1.0, 1.25, 1.5];

  static Future<void> show(
    BuildContext context, {
    required double currentSpeed,
    required ValueChanged<double> onSpeedChanged,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => PlayerSpeedSheet(
        initialSpeed: currentSpeed,
        onSpeedChanged: onSpeedChanged,
      ),
    );
  }

  @override
  State<PlayerSpeedSheet> createState() => _PlayerSpeedSheetState();
}

class _PlayerSpeedSheetState extends State<PlayerSpeedSheet> {
  late int _selectedIndex;

  @override
  void initState() {
    super.initState();
    _selectedIndex = _indexForSpeed(widget.initialSpeed);
  }

  int _indexForSpeed(double speed) {
    var bestIdx = 2; // 1.0x
    var bestDiff = double.infinity;
    for (var i = 0; i < PlayerSpeedSheet.speeds.length; i++) {
      final d = (PlayerSpeedSheet.speeds[i] - speed).abs();
      if (d < bestDiff) {
        bestDiff = d;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  void _selectIndex(int index, {bool closeAfterTap = false}) {
    final clamped = index.clamp(0, PlayerSpeedSheet.speeds.length - 1);
    if (_selectedIndex != clamped) {
      setState(() => _selectedIndex = clamped);
      widget.onSpeedChanged(PlayerSpeedSheet.speeds[clamped]);
    } else if (closeAfterTap) {
      widget.onSpeedChanged(PlayerSpeedSheet.speeds[clamped]);
    }
    if (closeAfterTap && mounted) {
      Navigator.of(context).pop();
    }
  }

  void _handleLocalDx(double dx, double width, {bool closeAfterTap = false}) {
    if (width <= 0) return;
    final fraction = (dx / width).clamp(0.0, 1.0);
    final idx = (fraction * (PlayerSpeedSheet.speeds.length - 1)).round();
    _selectIndex(idx, closeAfterTap: closeAfterTap);
  }

  static String _labelFor(double s) =>
      s == s.roundToDouble() ? '${s.toInt()}x' : '${s}x';

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).pop(),
      child: Material(
        color: Colors.transparent,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: GestureDetector(
            onTap: () {}, // Prevent tap inside strip from immediately closing before handler
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(64, 28, 64, 32),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Color(0xF2000000),
                    Color(0xCC000000),
                    Colors.transparent,
                  ],
                ),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final totalWidth = constraints.maxWidth;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) => _handleLocalDx(
                      d.localPosition.dx,
                      totalWidth,
                      closeAfterTap: true,
                    ),
                    onHorizontalDragUpdate: (d) => _handleLocalDx(
                      d.localPosition.dx,
                      totalWidth,
                    ),
                    onHorizontalDragEnd: (_) => Navigator.of(context).pop(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: 48,
                          width: totalWidth,
                          child: CustomPaint(
                            painter: _SpeedCapsulePainter(
                              selectedIndex: _selectedIndex,
                              stopCount: PlayerSpeedSheet.speeds.length,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: totalWidth,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (var i = 0;
                                  i < PlayerSpeedSheet.speeds.length;
                                  i++)
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () =>
                                      _selectIndex(i, closeAfterTap: true),
                                  child: SizedBox(
                                    width: 56,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          _labelFor(PlayerSpeedSheet.speeds[i]),
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            color: i == _selectedIndex
                                                ? Colors.white
                                                : Colors.white70,
                                            fontSize: 15,
                                            fontWeight: i == _selectedIndex
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                          ),
                                        ),
                                        if (PlayerSpeedSheet.speeds[i] ==
                                            1.0) ...[
                                          const SizedBox(height: 4),
                                          const Text(
                                            'Normal',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeedCapsulePainter extends CustomPainter {
  const _SpeedCapsulePainter({
    required this.selectedIndex,
    required this.stopCount,
  });

  final int selectedIndex;
  final int stopCount;

  @override
  void paint(Canvas canvas, Size size) {
    const barHeight = 16.0;
    const cursorWidth = 4.5;
    const cursorHeight = 44.0;
    const gapAroundCursor = 8.0;

    final centerY = size.height / 2;
    final horizontalPad = 28.0;
    final usableWidth = size.width - horizontalPad * 2;
    if (usableWidth <= 0) return;

    final fraction = stopCount > 1 ? selectedIndex / (stopCount - 1) : 0.5;
    final cursorX = horizontalPad + usableWidth * fraction;
    final trackLeft = horizontalPad - 10;
    final trackRight = size.width - horizontalPad + 10;

    final activePaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    final inactivePaint = Paint()
      ..color = Colors.white38
      ..style = PaintingStyle.fill;

    // Left (active) capsule segment
    final leftSegEnd = (cursorX - gapAroundCursor).clamp(trackLeft, trackRight);
    if (leftSegEnd > trackLeft + 4) {
      final leftRect = RRect.fromRectAndCorners(
        Rect.fromLTRB(
          trackLeft,
          centerY - barHeight / 2,
          leftSegEnd,
          centerY + barHeight / 2,
        ),
        topLeft: const Radius.circular(barHeight / 2),
        bottomLeft: const Radius.circular(barHeight / 2),
        topRight: const Radius.circular(3),
        bottomRight: const Radius.circular(3),
      );
      canvas.drawRRect(leftRect, activePaint);
    }

    // Right (inactive) capsule segment
    final rightSegStart =
        (cursorX + gapAroundCursor).clamp(trackLeft, trackRight);
    if (trackRight > rightSegStart + 4) {
      final rightRect = RRect.fromRectAndCorners(
        Rect.fromLTRB(
          rightSegStart,
          centerY - barHeight / 2,
          trackRight,
          centerY + barHeight / 2,
        ),
        topLeft: const Radius.circular(3),
        bottomLeft: const Radius.circular(3),
        topRight: const Radius.circular(barHeight / 2),
        bottomRight: const Radius.circular(barHeight / 2),
      );
      canvas.drawRRect(rightRect, inactivePaint);
    }

    // Small dot indicators at each stop inside the capsule
    for (var i = 0; i < stopCount; i++) {
      if (i == selectedIndex) continue;
      final stopX = horizontalPad + usableWidth * (i / (stopCount - 1));
      final dotPaint = Paint()
        ..color = i < selectedIndex ? Colors.black38 : Colors.white
        ..style = PaintingStyle.fill;
      canvas.drawCircle(Offset(stopX, centerY), 2.5, dotPaint);
    }

    // Vertical white indicator pill at cursorX
    final cursorRRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(cursorX, centerY),
        width: cursorWidth,
        height: cursorHeight,
      ),
      const Radius.circular(cursorWidth / 2),
    );
    canvas.drawRRect(cursorRRect, activePaint);
  }

  @override
  bool shouldRepaint(covariant _SpeedCapsulePainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.stopCount != stopCount;
}
