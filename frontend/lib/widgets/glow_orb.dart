import 'package:flutter/material.dart';

import '../theme.dart';

/// The Tethr orb: radial orange sphere with expanding pulse rings and a
/// gentle breathing "bob" — matches voice states 1a/1b of the design.
class GlowOrb extends StatefulWidget {
  final double size;
  final bool fastPulse;
  final Widget? overlay;

  const GlowOrb({super.key, this.size = 196, this.fastPulse = false, this.overlay});

  @override
  State<GlowOrb> createState() => _GlowOrbState();
}

class _GlowOrbState extends State<GlowOrb> with TickerProviderStateMixin {
  late final AnimationController _pulse;
  late final AnimationController _bob;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.fastPulse ? 2200 : 2800),
    )..repeat();
    _bob = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.fastPulse ? 2200 : 3400),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    _bob.dispose();
    super.dispose();
  }

  Widget _ring(double phaseShift, Color color) {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, _) {
        final t = (_pulse.value + phaseShift) % 1.0;
        final scale = .85 + t * 1.3;
        final opacity = t < .7 ? (.55 * (1 - t / .7)) : 0.0;
        return Transform.scale(
          scale: scale,
          child: Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withValues(alpha: opacity),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final orbSize = widget.size * (150 / 196);
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          _ring(0, const Color(0xFFFF5A28).withValues(alpha: .55)),
          _ring(.5, const Color(0xFFF0261C).withValues(alpha: .4)),
          AnimatedBuilder(
            animation: _bob,
            builder: (context, child) => Transform.scale(
              scale: 1 + .055 * Curves.easeInOut.transform(_bob.value),
              child: child,
            ),
            child: Container(
              width: orbSize,
              height: orbSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const RadialGradient(
                  center: Alignment(-.28, -.4),
                  colors: [
                    TethrColors.orbLight,
                    TethrColors.orbMid,
                    TethrColors.orbDeep,
                  ],
                  stops: [0, .46, 1],
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFFFF4A1E).withValues(alpha: .5),
                    blurRadius: 64,
                    spreadRadius: 8,
                  ),
                  BoxShadow(
                    color: const Color(0xFFE0201A).withValues(alpha: .6),
                    blurRadius: 44,
                    offset: const Offset(0, 20),
                    spreadRadius: -12,
                  ),
                ],
              ),
            ),
          ),
          if (widget.overlay != null) widget.overlay!,
        ],
      ),
    );
  }
}
