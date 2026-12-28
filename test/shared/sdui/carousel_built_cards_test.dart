// A row under the D-pad: a step builds only the card coming in, the cards
// kept from before never show old data, and the screen reader is told where
// things are once the row stands still, not at every frame of the glide.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/shared/sdui/blocks/card_carousel_block_view.dart';
import 'package:pileus/shared/sdui/sdui_block.dart';
import 'package:pileus/shared/utils/held_glide.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';

void main() {
  setUp(RowHoldPacer.reset);
  tearDown(() => uiAnimations = true);

  Widget row({
    int count = 20,
    bool live = false,
    bool ranked = false,
    bool more = false,
    double? width,
    String title = 'T',
    String badge = '',
    void Function(FocusNode)? first,
    void Function(String)? tapped,
  }) =>
      MaterialApp(
        home: Scaffold(
          body: CardCarouselBlockView(
            block: CardCarouselBlock(
              sectionId: 'row',
              pluginId: 'p',
              variant: live ? SduiCardVariant.live : SduiCardVariant.poster,
              ranked: ranked,
              isFirstSection: false,
              items: [
                for (var i = 0; i < count; i++)
                  SduiCardItem(
                      id: 'i$i',
                      title: '$title$i',
                      imageUrl: '',
                      badge: badge,
                      rank: i + 1),
              ],
            ),
            loadMore: more
                ? CarouselLoadMore(
                    isLoading: false,
                    failed: false,
                    onLoad: () {},
                    loadAhead: 0)
                : null,
            availableWidthOverride: width,
            visibleCardsOverride: 5,
            interaction: CardCarouselInteraction(
                onFirstCardFocus: first, onItemTap: tapped),
          ),
        ),
      );

  Future<void> open(
      WidgetTester tester, Widget Function(void Function(FocusNode)) w) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FocusNode? first;
    await tester.pumpWidget(w((n) => first = n));
    await tester.pumpAndSettle();
    first!.requestFocus();
    await tester.pumpAndSettle();
  }

  Future<void> right(WidgetTester tester, int times) async {
    for (var i = 0; i < times; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
  }

  // The cards built by the row, by key.
  Map<Key, Widget> cards(WidgetTester tester) => {
        for (final w in tester.widgetList<RepaintBoundary>(find.descendant(
            of: find.byType(Row).first,
            matching: find.byType(RepaintBoundary))))
          if (w.key case final k?) k: w,
      };

  for (final live in [false, true]) {
    testWidgets('a step that moves the row builds one card (live: $live)',
        (tester) async {
      await open(tester, (f) => row(live: live, first: f));
      await right(tester, 7);
      final before = cards(tester);
      await right(tester, 1);
      final after = cards(tester);
      final made = [
        for (final e in after.entries)
          if (!identical(before[e.key], e.value)) e.key
      ];
      expect(after.keys.toSet(), isNot(before.keys.toSet()),
          reason: 'the row must have moved');
      expect(made, hasLength(1), reason: 'built again: $made');
    });
  }

  testWidgets('new titles, badges and sizes reach the cards already built',
      (tester) async {
    await open(tester, (f) => row(first: f));
    await right(tester, 6);
    expect(find.text('T6'), findsOneWidget);

    await tester.pumpWidget(row(title: 'N', badge: 'new'));
    await tester.pumpAndSettle();
    expect(find.text('T6'), findsNothing);
    expect(find.text('N6'), findsOneWidget);
    expect(find.text('Novità'), findsWidgets);

    final card = find.byKey(const ValueKey('p_i6_6'));
    final wide = tester.getSize(card).width;
    await tester.pumpWidget(row(title: 'N', width: 1200));
    await tester.pumpAndSettle();
    expect(find.text('Novità'), findsNothing);
    expect(tester.getSize(card).width, lessThan(wide - 50));
    // The screen itself, with the same widget above: only MediaQuery says so.
    final w = row(title: 'N');
    await tester.pumpWidget(w);
    await tester.pumpAndSettle();
    expect(tester.getSize(card).width, wide);
    tester.view.physicalSize = const Size(1280, 720);
    await tester.pumpAndSettle();
    expect(tester.getSize(card).width, lessThan(wide - 50));
  });

  testWidgets('a row turned into a Top 10 gets its numbers', (tester) async {
    await open(tester, (f) => row(count: 10, first: f));
    final card = find.byKey(const ValueKey('p_i0_0'));
    final plain = tester.getSize(card).width;
    await tester.pumpWidget(row(count: 10, ranked: true));
    await tester.pumpAndSettle();
    expect(tester.getSize(card).width, greaterThan(plain));
  });

  testWidgets('a page coming in: the focus is on its first card, and goes on',
      (tester) async {
    final opened = <String>[];
    await open(
        tester, (f) => row(count: 8, more: true, first: f, tapped: opened.add));
    // To the load-more card: its spinner never settles.
    for (var i = 0; i < 8; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    await tester.pumpWidget(row(count: 24, more: true, tapped: opened.add));
    await tester.pump();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 100));
    await right(tester, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 100));
    expect(opened, ['i8', 'i10']);
  });

  testWidgets('a card is touched where it is drawn, also halfway',
      (tester) async {
    final opened = <String>[];
    await open(tester, (f) => row(first: f, tapped: opened.add));
    await right(tester, 6);
    await tester.tap(find.byKey(const ValueKey('p_i4_4')));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.byKey(const ValueKey('p_i5_5')));
    await tester.pumpAndSettle();
    expect(opened, ['i4', 'i5']);
  });

  testWidgets('semantics: not during the glide, right once still',
      (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester, (f) => row(first: f));
    await right(tester, 6);

    // Where the screen reader believes the card is.
    double heard() {
      SemanticsNode? n = tester.getSemantics(find.bySemanticsLabel('T5'));
      var r = n.rect;
      while (n != null) {
        if (n.transform case final t?) r = MatrixUtils.transformRect(t, r);
        n = n.parent;
      }
      return r.left;
    }

    double drawn() =>
        tester.getTopLeft(find.byKey(const ValueKey('p_i5_5'))).dx;
    expect(heard(), moreOrLessEquals(drawn(), epsilon: 1));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(); // The focus moves: semantics of its own.
    await tester.pump(const Duration(milliseconds: 160)); // The ring is done.
    var updates = 0;
    void count() => updates++;
    final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;
    owner.addListener(count);
    final from = drawn();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(drawn(), lessThan(from), reason: 'it must be gliding');
    expect(updates, 0);
    await tester.pumpAndSettle();
    owner.removeListener(count);
    expect(updates, greaterThan(0));
    expect(heard(), moreOrLessEquals(drawn(), epsilon: 1));

    // At once, with the animations off.
    uiAnimations = false;
    final x = drawn();
    await right(tester, 1);
    expect(drawn(), lessThan(x));
    expect(heard(), moreOrLessEquals(drawn(), epsilon: 1));
    handle.dispose();
  });

  testWidgets('a frame of the glide paints no card, nor what is around the row',
      (tester) async {
    var around = 0, inside = 0;
    Widget at(double x) => Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(children: [
            CustomPaint(
                painter: _Count(() => around++), size: const Size(9, 9)),
            RowGlide(
                offset: x,
                stride: 100,
                child: CustomPaint(
                    painter: _Count(() => inside++), size: const Size(9, 9))),
          ]),
        );
    await tester.pumpWidget(at(0));
    await tester.pumpWidget(at(100));
    around = inside = 0;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect((around, inside), (0, 0));
    expect(tester.binding.hasScheduledFrame, isTrue);
  });
}

class _Count extends CustomPainter {
  _Count(this.painted);
  final VoidCallback painted;
  @override
  void paint(Canvas canvas, Size size) => painted();
  @override
  bool shouldRepaint(_Count old) => false;
}
