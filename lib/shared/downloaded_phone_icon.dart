import 'package:flutter/material.dart';

/// The Netflix-style "Downloaded to device" icon: a smartphone frame with top &
/// bottom bezels and a checkmark centered on the screen.
class DownloadedPhoneIcon extends StatelessWidget {
  const DownloadedPhoneIcon({
    super.key,
    this.size = 24,
    this.color = Colors.white,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size * 0.82,
      height: size,
      child: CustomPaint(
        size: Size(size * 0.82, size),
        painter: _DownloadedPhonePainter(color: color),
      ),
    );
  }
}

class _DownloadedPhonePainter extends CustomPainter {
  _DownloadedPhonePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(1, 1, size.width - 2, size.height - 2),
      const Radius.circular(3.5),
    );
    canvas.drawRRect(rect, strokePaint);

    // Top bezel bar
    final topBar = RRect.fromRectAndCorners(
      Rect.fromLTWH(1, 1, size.width - 2, size.height * 0.12),
      topLeft: const Radius.circular(3.5),
      topRight: const Radius.circular(3.5),
    );
    canvas.drawRRect(topBar, fillPaint);

    // Bottom bezel bar
    final bottomBar = RRect.fromRectAndCorners(
      Rect.fromLTWH(
        1,
        size.height - size.height * 0.12 - 1,
        size.width - 2,
        size.height * 0.12,
      ),
      bottomLeft: const Radius.circular(3.5),
      bottomRight: const Radius.circular(3.5),
    );
    canvas.drawRRect(bottomBar, fillPaint);

    // Checkmark inside screen
    final checkPath = Path();
    final leftX = size.width * 0.28;
    final leftY = size.height * 0.51;
    final midX = size.width * 0.44;
    final midY = size.height * 0.66;
    final rightX = size.width * 0.74;
    final rightY = size.height * 0.38;

    checkPath.moveTo(leftX, leftY);
    checkPath.lineTo(midX, midY);
    checkPath.lineTo(rightX, rightY);

    final checkPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(checkPath, checkPaint);
  }

  @override
  bool shouldRepaint(covariant _DownloadedPhonePainter oldDelegate) =>
      oldDelegate.color != color;
}
