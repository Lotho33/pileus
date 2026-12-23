import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';

/// A held ←/→ moves a card every RowHoldPacer.step at most; presses always.
void main() {
  const r = LogicalKeyboardKey.arrowRight;
  Duration ms(int v) => Duration(milliseconds: v);
  setUp(RowHoldPacer.reset);

  test('repeats every 50 ms step every 170 ms or so', () {
    final steps = [
      for (var t = 0; t <= 1000; t += 50)
        if (RowHoldPacer.allow(r, t > 0, ms(t))) t
    ];
    expect(steps, [0, 200, 400, 600, 800, 1000]);
  });

  test('a KeyDown cascade (no KeyRepeatEvent) is paced too', () {
    expect(RowHoldPacer.allow(r, false, ms(0)), isTrue);
    expect(RowHoldPacer.allow(r, false, ms(50)), isFalse);
    expect(RowHoldPacer.allow(r, false, ms(180)), isTrue);
  });

  test('separate presses are never dropped', () {
    expect(RowHoldPacer.allow(r, false, ms(0)), isTrue);
    expect(RowHoldPacer.allow(r, false, ms(300)), isTrue);
    expect(RowHoldPacer.allow(r, false, ms(600)), isTrue);
  });
}
