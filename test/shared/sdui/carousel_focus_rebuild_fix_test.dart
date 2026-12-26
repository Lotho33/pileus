// Regression test for fixed_carousel.dart: a ←/→ step that only moves the
// highlight must not rebuild the rendered window.
//
// Every poster card draws its own focus ring from its own FocusNode
// (_PosterCardViewState), so the row's _focusedIndex feeds nothing but
// edgeScrollFirst — and edgeScrollFirst only steps the row when focus gets
// within a card of an edge (see lib/shared/utils/edge_scroll.dart: "Most
// presses move only the highlight, not the whole row"). setState on every
// focus change therefore rebuilt all ~13 windowed cards and restarted the
// translate tween for a move that changes nothing on screen.
//
// A rebuilt card shows up as a *new* widget instance above it (the keyed
// RepaintBoundary is built by the row itself), so instance identity is the
// probe: untouched cards keep the very same instance.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/sdui/blocks/card_carousel_block_view.dart';
import 'package:pileus/shared/sdui/sdui_block.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';

const String _plugin = 'p';
const int _items = 20;
const int _visible = 5;

Key _cardKey(int i) => ValueKey('${_plugin}_item${i}_$i');

List<Object> _windowInstances(WidgetTester tester, int count) => [
      for (var i = 0; i < count; i++)
        find.byKey(_cardKey(i)).evaluate().single.widget,
    ];

// The window is _visible + 2*kBuf wide (kBuf = 3), so at rest indices 0..7.
const int _window = 8;

Future<FocusNode> _pumpRow(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  // The hold pacer is a process-wide static on a real Stopwatch: clear it so
  // each press here reads as the fresh press it is.
  RowHoldPacer.reset();

  FocusNode? firstCard;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: CardCarouselBlockView(
        block: CardCarouselBlock(
          sectionId: 'row',
          pluginId: _plugin,
          variant: SduiCardVariant.poster,
          items: [
            for (var i = 0; i < _items; i++)
              SduiCardItem(id: 'item$i', title: 'T$i', imageUrl: ''),
          ],
          isFirstSection: false,
        ),
        interaction: CardCarouselInteraction(
          onFirstCardFocus: (node) => firstCard = node,
        ),
        visibleCardsOverride: _visible,
      ),
    ),
  ));
  await tester.pumpAndSettle();
  firstCard!.requestFocus();
  await tester.pumpAndSettle();
  return firstCard!;
}

void main() {
  testWidgets('highlight-only step rebuilds no card', (tester) async {
    final firstCard = await _pumpRow(tester);
    final before = _windowInstances(tester, _window);

    // First card → second: inside the window, the row does not slide.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(firstCard.hasFocus, isFalse,
        reason: 'the press must have moved focus inside the row');

    final after = _windowInstances(tester, _window);
    for (var i = 0; i < _window; i++) {
      expect(after[i], same(before[i]),
          reason: 'card $i was rebuilt by a step that does not move the row');
    }
  });

  testWidgets('row still slides when focus reaches the edge', (tester) async {
    final firstCard = await _pumpRow(tester);
    final x0 = tester.getTopLeft(find.byKey(_cardKey(0))).dx;

    // Five visible cards and a one-card margin: landing on the fifth slides
    // the row by one slot.
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
    expect(firstCard.hasFocus, isFalse);
    expect(tester.getTopLeft(find.byKey(_cardKey(0))).dx, lessThan(x0),
        reason: 'the window must still translate on an edge step');
  });
}
