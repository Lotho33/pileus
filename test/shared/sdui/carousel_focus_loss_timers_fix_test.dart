// Regression test for poster_card.dart's onFocusChange: a held OK (or a
// debounced tap) must not outlive the card's focus.
//
// TV remotes hand a held key's KeyUp only to the node that is focused *now*
// (see held_key_gate.dart's doc), so pressing Right while OK is still held
// leaves the old card with a pending 700 ms long-press / 60 ms tap timer and
// _selectHeld stuck true. Before the fix those timers fired on an item the
// user had already left, and the next OK press on that card was swallowed.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/sdui/blocks/card_carousel_block_view.dart';
import 'package:pileus/shared/sdui/sdui_block.dart';

class _Harness {
  final List<String> taps = [];
  final List<String> longPresses = [];
  late final FocusNode firstCard;
}

Future<_Harness> _pumpCarousel(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final h = _Harness();
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: CardCarouselBlockView(
        block: CardCarouselBlock(
          sectionId: 'row',
          pluginId: 'p',
          variant: SduiCardVariant.poster,
          items: [
            for (final id in ['a', 'b', 'c'])
              SduiCardItem(id: id, title: id.toUpperCase(), imageUrl: ''),
          ],
          isFirstSection: false,
        ),
        interaction: CardCarouselInteraction(
          onItemTap: h.taps.add,
          onItemLongPress: h.longPresses.add,
          onFirstCardFocus: (node) => h.firstCard = node,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  h.firstCard.requestFocus();
  await tester.pumpAndSettle();
  expect(h.firstCard.hasFocus, isTrue);
  return h;
}

void main() {
  testWidgets('long-press must not fire on a card focus has left',
      (tester) async {
    final h = await _pumpCarousel(tester);

    // OK held on card 'a'…
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 100));
    // …and Right before the 700 ms elapses: focus moves to card 'b' and the
    // KeyUp of OK is never delivered back to 'a'.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump();
    expect(h.firstCard.hasFocus, isFalse);

    await tester.pump(const Duration(milliseconds: 800));
    expect(h.longPresses, isEmpty);
  });

  testWidgets('debounced tap must not fire on a card focus has left',
      (tester) async {
    final h = await _pumpCarousel(tester);

    // Quick OK press: the KeyUp arms the 60 ms tap debounce…
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 10));
    // …and focus leaves the card before that window closes.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump();
    expect(h.firstCard.hasFocus, isFalse);

    await tester.pump(const Duration(milliseconds: 200));
    expect(h.taps, isEmpty);
  });

  testWidgets('first OK press after regaining focus must not be swallowed',
      (tester) async {
    final h = await _pumpCarousel(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(h.firstCard.hasFocus, isFalse);

    // Back onto card 'a': a fresh OK press must tap it, not be eaten by
    // leftover _selectHeld / _contextMenuShown state.
    h.firstCard.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 200));
    expect(h.taps, ['a']);
  });
}
