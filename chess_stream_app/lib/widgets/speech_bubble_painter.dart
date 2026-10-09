import 'package:flutter/material.dart';

class SpeechBubblePainter extends CustomPainter {
  final Color color;
  final Color borderColor;
  final double borderWidth;
  final double borderRadius;
  final double arrowWidth;
  final double arrowHeight;
  final double arrowX;

  SpeechBubblePainter({
    required this.color,
    required this.borderColor,
    this.borderWidth = 1.5,
    this.borderRadius = 12.0,
    this.arrowWidth = 16.0,
    this.arrowHeight = 10.0,
    required this.arrowX,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final borderPaint = Paint()
      ..color = borderColor
      ..strokeWidth = borderWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final double w = size.width;
    final double h = size.height;
    final double bodyHeight = h - arrowHeight;

    // Constrain arrowX to stay inside the bubble borders safely
    final double minArrowX = borderRadius + arrowWidth / 2 + borderWidth;
    final double maxArrowX = w - borderRadius - arrowWidth / 2 - borderWidth;
    final double safeArrowX = arrowX.clamp(minArrowX, maxArrowX);

    final path = Path()
      ..moveTo(borderRadius, 0)
      ..lineTo(w - borderRadius, 0)
      ..quadraticBezierTo(w, 0, w, borderRadius)
      ..lineTo(w, bodyHeight - borderRadius)
      ..quadraticBezierTo(w, bodyHeight, w - borderRadius, bodyHeight)
      // Bottom edge containing the arrow pointing down
      ..lineTo(safeArrowX + arrowWidth / 2, bodyHeight)
      ..lineTo(safeArrowX, h)
      ..lineTo(safeArrowX - arrowWidth / 2, bodyHeight)
      ..lineTo(borderRadius, bodyHeight)
      ..quadraticBezierTo(0, bodyHeight, 0, bodyHeight - borderRadius)
      ..lineTo(0, borderRadius)
      ..quadraticBezierTo(0, 0, borderRadius, 0)
      ..close();

    // Shadow
    canvas.drawShadow(path.shift(const Offset(0, 4)), Colors.black, 12, true);
    // Fill background
    canvas.drawPath(path, paint);
    // Draw outline border
    canvas.drawPath(path, borderPaint);
  }

  @override
  bool shouldRepaint(covariant SpeechBubblePainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.borderColor != borderColor ||
        oldDelegate.borderWidth != borderWidth ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.arrowWidth != arrowWidth ||
        oldDelegate.arrowHeight != arrowHeight ||
        oldDelegate.arrowX != arrowX;
  }
}
