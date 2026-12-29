// An arrow held down over a TV list (songs, episodes, the audio rows): at
// every step the list stood still for a frame, eight times a second.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/utils/held_glide.dart';

void main() {
  testWidgets('held: it moves on in every frame', (tester) async {
    final s = ScrollController();
    addTearDown(s.dispose);
    await tester.pumpWidget(MaterialApp(
        home: ListView.builder(
            controller: s,
            itemExtent: 50,
            itemCount: 200,
            itemBuilder: (_, i) => Text('$i'))));
    var last = 0.0;
    for (var step = 1; step <= 8; step++) {
      holdScrollTo(s, step * 50,
          stride: 50, interval: const Duration(milliseconds: 112));
      for (var f = 0; f < 7; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (step > 1) {
          expect(s.offset, greaterThan(last), reason: 'step $step frame $f');
          // Nor does it leap to make up for it.
          expect(s.offset - last, lessThan(12));
        }
        last = s.offset;
      }
    }
    await tester.pump(const Duration(seconds: 1));
    expect(s.offset, 400);
  });
}
