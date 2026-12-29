// Typing the server's address on the TV: the field grew at the first letter
// (its hint is smaller) and the keyboard under the focus moved.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/widgets/on_screen_text_display.dart';

void main() {
  testWidgets('as tall empty as filled', (tester) async {
    final c = TextEditingController();
    addTearDown(c.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Center(
            child: OnScreenTextDisplay(
                controller: c,
                hintText: '192.168.1.10',
                hintStyle: const TextStyle(fontSize: 18),
                style: const TextStyle(fontSize: 28),
                contentPadding: const EdgeInsets.all(10),
                fillColor: Colors.black,
                borderColor: Colors.white))));
    double height() => tester.getSize(find.byType(OnScreenTextDisplay)).height;
    final empty = height();
    c.text = '1';
    await tester.pump();
    expect(height(), empty);
  });
}
