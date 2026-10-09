import 'package:flutter/material.dart';

class BubbleButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final bool compact;
  final double rotateTurns;

  const BubbleButton({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.compact = false,
    this.rotateTurns = 0.0,
  });

  @override
  State<BubbleButton> createState() => _BubbleButtonState();
}

class _BubbleButtonState extends State<BubbleButton> {
  bool _isPressed = false;

  @override
  Widget build(BuildContext context) {
    // Dynamically darken the color using HSL values for 3D sphere gradient shading
    final Color darkColor = HSLColor.fromColor(widget.color)
        .withLightness((HSLColor.fromColor(widget.color).lightness - 0.25).clamp(0.0, 1.0))
        .toColor();

    final double btnSize = widget.compact ? 32 : 44;
    final double iconSize = widget.compact ? 16 : 20;

    return GestureDetector(
      onTapDown: (_) => setState(() => _isPressed = true),
      onTapUp: (_) => setState(() => _isPressed = false),
      onTapCancel: () => setState(() => _isPressed = false),
      onTap: widget.onTap,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 100),
              transform: Matrix4.translationValues(0, _isPressed ? 3 : 0, 0),
              width: btnSize,
              height: btnSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withOpacity(0.3), width: 1.2),
                gradient: RadialGradient(
                  colors: [
                    widget.color.withOpacity(0.95),
                    darkColor,
                  ],
                  center: const Alignment(-0.35, -0.35),
                  radius: 0.75,
                ),
                boxShadow: _isPressed
                    ? [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.3),
                          blurRadius: 1,
                          offset: const Offset(0, 1),
                        ),
                      ]
                    : [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.45),
                          blurRadius: 5,
                          offset: const Offset(0, 4),
                        ),
                      ],
              ),
              child: AnimatedRotation(
                turns: widget.rotateTurns,
                duration: const Duration(milliseconds: 300),
                child: Icon(
                  widget.icon,
                  color: Colors.white,
                  size: iconSize,
                ),
              ),
            ),
            if (!widget.compact) ...[
              const SizedBox(height: 4),
              Text(
                widget.label,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: Colors.white70,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
