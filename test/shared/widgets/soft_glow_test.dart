import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/widgets/soft_glow.dart';

const _glow = RadialGradient(
  center: Alignment(0, -0.3),
  radius: 1.0,
  colors: [Color(0xFF7C6AF7), Color(0xFF0D0D1A)],
);

Future<List<int>> _pixels(void Function(Canvas, Size) draw) async {
  const size = Size(960, 540);
  final rec = ui.PictureRecorder();
  draw(Canvas(rec), size);
  final img = await rec.endRecording().toImage(960, 540);
  final data = await img.toByteData();
  img.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  test('looks the same as the gradient drawn at full size', () async {
    final want = await _pixels((c, s) => c.drawRect(Offset.zero & s,
        Paint()..shader = _glow.createShader(Offset.zero & s)));
    final got = await _pixels(const SoftGlowPainter(_glow, null).paint);
    var worst = 0;
    for (var i = 0; i < want.length; i++) {
      final d = (want[i] - got[i]).abs();
      if (d > worst) worst = d;
    }
    expect(worst, lessThanOrEqualTo(2));
  });

  // The widget fills its box: 800x600 in a test.
  testWidgets('never works out a distance past 256 points', (tester) async {
    await tester.pumpWidget(const SoftGlow(_glow));
    expect(
        find.byType(CustomPaint),
        paints
          ..scale(x: 8.0)
          ..rect(rect: const Rect.fromLTWH(0, 0, 100, 75)));
  });
}
