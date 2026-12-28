import 'package:flutter/widgets.dart';

/// A [RadialGradient] over the whole box, drawn small and scaled up.
///
/// On the GPU of a cheap TV box the shader works out each pixel's distance
/// from the centre with 16-bit numbers: past 256 points its square doesn't
/// fit, and the glow ended there in a hard-edged circle instead of fading
/// out. Drawn within a box this small the distance never gets that far.
class SoftGlow extends StatelessWidget {
  final RadialGradient gradient;
  const SoftGlow(this.gradient, {super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
      painter: SoftGlowPainter(gradient, Directionality.maybeOf(context)),
      size: Size.infinite);
}

@visibleForTesting
class SoftGlowPainter extends CustomPainter {
  final RadialGradient gradient;
  final TextDirection? direction;
  const SoftGlowPainter(this.gradient, this.direction);

  /// The longest side of the box the gradient is worked out in.
  static const maxSide = 100.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final k = size.longestSide / maxSide;
    final small = Offset.zero & (size / k);
    canvas
      ..save()
      ..scale(k)
      ..drawRect(
          small,
          Paint()
            ..shader = gradient.createShader(small, textDirection: direction))
      ..restore();
  }

  @override
  bool shouldRepaint(SoftGlowPainter old) =>
      old.gradient != gradient || old.direction != direction;
}
