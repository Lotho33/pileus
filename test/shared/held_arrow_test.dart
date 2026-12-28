import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/utils/held_arrow.dart';

void main() {
  const down = LogicalKeyboardKey.arrowDown, up = LogicalKeyboardKey.arrowUp;

  testWidgets('repeats until the key is up, whoever has the focus',
      (tester) async {
    var steps = 0;
    final hold = HeldArrow(
        initialDelay: const Duration(milliseconds: 380),
        interval: const Duration(milliseconds: 100),
        onTick: (_) => ++steps < 100);
    addTearDown(hold.stop);
    final card = FocusNode(), park = FocusNode();
    addTearDown(card.dispose);
    addTearDown(park.dispose);
    await tester.pumpWidget(Column(children: [
      Focus(
          focusNode: card,
          onKeyEvent: (_, e) {
            if (e is! KeyDownEvent) return KeyEventResult.ignored;
            hold.down(e.logicalKey);
            park.requestFocus();
            return KeyEventResult.handled;
          },
          child: const SizedBox()),
      Focus(focusNode: park, child: const SizedBox()),
    ]));
    card.requestFocus();
    await tester.pump();

    // A tap: the focus is elsewhere by the time the key is up.
    await tester.sendKeyDownEvent(down);
    await tester.pump();
    expect(park.hasFocus, isTrue);
    await tester.sendKeyUpEvent(down);
    expect(hold.key, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(steps, 0);

    // A hold goes on, and stops at its release.
    card.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(down);
    await tester.pump(const Duration(milliseconds: 380));
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(steps, 4);
    await tester.sendKeyUpEvent(down);
    await tester.pump(const Duration(seconds: 2));
    expect(steps, 4);
  });

  testWidgets('another key up changes nothing, the end of the road stops it',
      (tester) async {
    var steps = 0;
    final hold = HeldArrow(
        initialDelay: const Duration(milliseconds: 100),
        interval: const Duration(milliseconds: 100),
        onTick: (_) => ++steps < 3);
    addTearDown(hold.stop);
    hold.down(LogicalKeyboardKey.select);
    expect(hold.key, isNull);
    hold.down(up);
    hold.up(down);
    expect(hold.key, up);
    for (var i = 0; i < 9; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(steps, 3);
    expect(hold.key, isNull);
    // The remote's own repeats: no steps of ours, still held.
    hold.down(up);
    hold.leaveToRepeats();
    await tester.pump(const Duration(seconds: 1));
    expect(steps, 3);
    expect(hold.key, up);
  });
}
