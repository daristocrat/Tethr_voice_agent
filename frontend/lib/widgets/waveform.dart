import 'package:flutter/material.dart';

/// Animated equalizer bars — each bar oscillates scaleY .22 -> 1 with a
/// stagger, matching the design's `wv` keyframes.
class Waveform extends StatefulWidget {
  final List<Color> colors;
  final double barWidth;
  final double height;
  final Duration period;
  final List<double>? heights;

  const Waveform({
    super.key,
    required this.colors,
    this.barWidth = 4,
    this.height = 26,
    this.period = const Duration(milliseconds: 1000),
    this.heights,
  });

  @override
  State<Waveform> createState() => _WaveformState();
}

class _WaveformState extends State<Waveform> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.period)..repeat();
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
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.colors.length; i++) ...[
              if (i > 0) SizedBox(width: widget.barWidth * .75),
              _bar(i),
            ],
          ],
        );
      },
    );
  }

  Widget _bar(int i) {
    final delay = i * .12 % 1.0;
    final t = (_ctrl.value + 1 - delay) % 1.0;
    // Mirror the CSS keyframes: scaleY .22 at 0/100%, 1.0 at 50%.
    final wave = .22 + .78 * Curves.easeInOut.transform(1 - (2 * t - 1).abs());
    final barHeight = widget.heights != null
        ? widget.heights![i % widget.heights!.length]
        : widget.height;
    return SizedBox(
      height: widget.height,
      child: Center(
        child: Container(
          width: widget.barWidth,
          height: barHeight * wave,
          decoration: BoxDecoration(
            color: widget.colors[i],
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      ),
    );
  }
}
