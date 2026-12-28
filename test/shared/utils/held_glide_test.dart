import 'dart:math' as math;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/shared/sdui/blocks/card_carousel_block_view.dart';
import 'package:pileus/shared/sdui/sdui_block.dart';
import 'package:pileus/shared/utils/held_glide.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';

/// A row under a held arrow, frame by frame: one speed until the key is let
/// go or the row ends, much the same for posters, a Top 10 and live events.
void main() {
  const frame = Duration(milliseconds: 16);
  var clock = Duration.zero;

  setUp(() {
    RowHoldPacer.reset();
    clock = Duration.zero;
    RowHoldPacer.now = () => clock;
  });
  tearDown(() {
    RowHoldPacer.reset();
    uiAnimations = true;
  });

  Widget row(int count,
          {bool ranked = false,
          bool live = false,
          bool more = false,
          void Function(FocusNode)? first}) =>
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
                      id: 'i$i', title: 'T$i', imageUrl: '', rank: i + 1),
              ],
            ),
            loadMore: more
                ? CarouselLoadMore(
                    isLoading: true, failed: false, onLoad: () {}, loadAhead: 3)
                : null,
            interaction: CardCarouselInteraction(onFirstCardFocus: first),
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

  // Where the row is: how far its strip has gone to the left.
  double at(WidgetTester tester) => -tester
      .getTopLeft(find
          .descendant(of: find.byType(RowGlide), matching: find.byType(Padding))
          .first)
      .dx;

  // → held for [ms], a repeat every [every]; px/s of each frame.
  Future<List<double>> hold(WidgetTester tester, int ms,
      {int every = 50, Future<void> Function(int t)? on}) async {
    final speeds = <double>[];
    var next = every;
    var x = at(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    for (var t = 0; t < ms; t += 16) {
      clock += frame;
      if (t >= next) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        next += every;
      }
      await on?.call(t);
      await tester.pump(frame);
      final now = at(tester);
      speeds.add((now - x) / .016);
      x = now;
    }
    return speeds;
  }

  double mean(List<double> v) => v.reduce((a, b) => a + b) / v.length;

  for (final every in [33, 50, 110]) {
    testWidgets('one speed, repeats every $every ms', (tester) async {
      await open(tester, (f) => row(60, first: f));
      final v = await hold(tester, 4000, every: every);
      final cruise = v.sublist(v.length ~/ 2);
      final m = mean(cruise);
      expect(m, greaterThan(800));
      expect(cruise.reduce(math.max), lessThan(m * 1.15));
      expect(cruise.reduce(math.min), greaterThan(m * .85));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      // Let go: it slows down, never faster, never back.
      var x = at(tester), last = m * 1.15;
      for (var i = 0; i < 60; i++) {
        clock += frame;
        await tester.pump(frame);
        final s = (at(tester) - x) / .016;
        x = at(tester);
        expect(s, inInclusiveRange(-1, last + 1));
        last = math.max(s, 1);
      }
      expect(last, 1, reason: 'still going');
    });
  }

  testWidgets('posters, a Top 10, live events: about as fast', (tester) async {
    final speeds = <String, double>{};
    for (final (name, ranked, live) in [
      ('posters', false, false),
      ('top', true, false),
      ('live', false, true),
    ]) {
      RowHoldPacer.reset();
      RowHoldPacer.now = () => clock;
      await tester.pumpWidget(const SizedBox());
      await open(tester, (f) => row(60, ranked: ranked, live: live, first: f));
      final v = await hold(tester, 1900);
      speeds[name] = mean(v.sublist(v.length ~/ 2, v.length));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      clock += const Duration(seconds: 2);
    }
    final all = speeds.values;
    expect(all.reduce(math.max) / all.reduce(math.min), lessThan(1.35),
        reason: '$speeds');
  });

  testWidgets('a page coming in under a held arrow: no leap', (tester) async {
    FocusNode? node;
    void keep(FocusNode n) => node ??= n;
    await open(
        tester,
        (f) => row(14, more: true, first: (n) {
              keep(n);
              f(n);
            }));
    var top = 0.0;
    final v = await hold(tester, 5200, on: (t) async {
      if (t >= 2992 && t < 3008) {
        await tester.pumpWidget(row(40, more: true, first: keep));
      }
    });
    // Before it: the speed of the hold. (It used to double: the margin lost at
    // the end and the next card in one step.)
    top = v.sublist(40, 120).reduce(math.max);
    expect(v.sublist(187).reduce(math.max), lessThan(top * 1.4));
    expect(v.sublist(187).reduce(math.min), greaterThan(-1));
    expect(mean(v.sublist(v.length - 40)), greaterThan(top * .6),
        reason: 'goes on into the new cards');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
  });

  testWidgets('a slow frame moves the row little; animations off: at once',
      (tester) async {
    await open(tester, (f) => row(60, first: f));
    await hold(tester, 2000);
    final x = at(tester);
    clock += const Duration(milliseconds: 400);
    await tester.pump(const Duration(milliseconds: 400));
    expect(at(tester) - x, lessThan(150));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    uiAnimations = false;
    final y = at(tester);
    clock += const Duration(seconds: 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(at(tester) - y, greaterThan(200));
  });

  testWidgets('a press glides as before', (tester) async {
    await open(tester, (f) => row(60, first: f));
    for (var i = 0; i < 12; i++) {
      clock += const Duration(seconds: 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
    final x = at(tester);
    clock += const Duration(seconds: 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 30));
    final half = at(tester) - x;
    await tester.pumpAndSettle();
    expect(half / (at(tester) - x),
        closeTo(Curves.easeOutCubic.transform(.5), .02));
  });
}
