import 'package:flutter/material.dart';

import '../theme.dart';

/// Three blinking orange dots — the assistant "typing" indicator.
class TypingDots extends StatefulWidget {
  const TypingDots({super.key});

  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final t = (_ctrl.value + 1 - i * (0.2 / 1.2)) % 1.0;
            final opacity = .2 + .8 * Curves.easeInOut.transform(1 - (2 * t - 1).abs());
            return Padding(
              padding: EdgeInsets.only(left: i == 0 ? 0 : 5),
              child: Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: TethrColors.orbMid.withValues(alpha: opacity),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}
