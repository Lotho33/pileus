// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/features/audio/presentation/audio_motion.dart';

/// The phone's player under the finger: as far as it moves, both ways, and
/// on at the speed it was let go at.
void main() {
  tearDown(() => uiAnimations = true);
  const page = ValueKey('page');

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NowPlayingRoute route;
    route = NowPlayingRoute(Builder(
      builder: (context) => Material(
        key: page,
        child: ListView(
            physics: PullToClosePhysics(route: route, height: 800),
            children: [
              for (var i = 0; i < 40; i++)
                SizedBox(height: 60, child: Text('$i'))
            ]),
      ),
    ));
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: key, home: const Scaffold(body: Text('sotto'))));
    key.currentState!.push(route);
    await tester.pumpAndSettle();
  }

  double top(WidgetTester tester) => tester.getTopLeft(find.byKey(page)).dy;
  double row(WidgetTester tester) => tester.getTopLeft(find.text('3')).dy;

  testWidgets('it follows the finger, back up too, then the list scrolls',
      (tester) async {
    await open(tester);
    final row0 = row(tester);
    final g = await tester.startGesture(const Offset(200, 200));
    await g.moveBy(const Offset(0, 30)); // the touch slop
    await tester.pump();
    final from = top(tester);
    for (final (by, page) in [(100, 100), (100, 200), (-60, 140), (30, 170)]) {
      await g.moveBy(Offset(0, by.toDouble()));
      await tester.pump();
      expect(top(tester) - from, closeTo(page, .5));
      // What is on the page moves with it, no more.
      expect(row(tester) - row0, closeTo(top(tester), .5));
    }
    // Past the top again: the page is back, the rest scrolls the list.
    await g.moveBy(Offset(0, -(top(tester) + 50)));
    await tester.pump();
    expect(top(tester), closeTo(0, .5));
    expect(row(tester) - row0, closeTo(-50, .5));
    // Down again: first the list to its top, then the page.
    await g.moveBy(const Offset(0, 80));
    await tester.pump();
    expect(top(tester), closeTo(30, .5));
    await g.up();
    await tester.pumpAndSettle();
    expect(top(tester), 0);
  });

  // Down by [px] at [speed] px/s, then the time it takes to go away, and how
  // much it moves in the first frame.
  Future<(int, double)> let(
      WidgetTester tester, double px, double speed) async {
    final g = await tester.startGesture(const Offset(200, 100));
    var t = Duration.zero;
    const n = 12;
    for (var i = 0; i < n; i++) {
      t += Duration(microseconds: (px / n / speed * 1e6).round());
      await g.moveBy(Offset(0, px / n), timeStamp: t);
      await tester.pump();
    }
    final y = top(tester);
    await g.up(timeStamp: t);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final step = top(tester) - y;
    var ms = 16;
    while (ms < 1000 &&
        find.byKey(page).evaluate().isNotEmpty &&
        tester.binding.hasScheduledFrame) {
      await tester.pump(const Duration(milliseconds: 16));
      ms += 16;
    }
    return (ms, step);
  }

  testWidgets('let go fast: on at the finger\'s speed', (tester) async {
    await open(tester);
    final (ms, step) = await let(tester, 240, 3000);
    expect(find.byKey(page), findsNothing);
    expect(step, closeTo(3000 * .016, 20));
    expect(ms, lessThan(450));
  });

  testWidgets('let go slowly, far down: it goes', (tester) async {
    await open(tester);
    final (ms, _) = await let(tester, 330, 250);
    expect(find.byKey(page), findsNothing);
    expect(ms, lessThan(400));
  });

  testWidgets('let go slowly near the top: it comes back', (tester) async {
    await open(tester);
    await let(tester, 100, 250);
    await tester.pumpAndSettle();
    expect(top(tester), 0);
  });

  testWidgets('thrown back up: it comes back, the list stays', (tester) async {
    await open(tester);
    final row0 = row(tester);
    final g = await tester.startGesture(const Offset(200, 100));
    var t = Duration.zero;
    Future<void> by(double px) async {
      t += const Duration(milliseconds: 16);
      await g.moveBy(Offset(0, px), timeStamp: t);
      await tester.pump();
    }

    for (var i = 0; i < 10; i++) {
      await by(40);
    }
    for (var i = 0; i < 6; i++) {
      await by(-15);
    }
    await g.up(timeStamp: t);
    await tester.pumpAndSettle();
    expect(top(tester), 0);
    expect(row(tester), row0);
  });

  testWidgets('animations off: it closes at once', (tester) async {
    await open(tester);
    uiAnimations = false;
    final g = await tester.startGesture(const Offset(200, 100));
    await g.moveBy(const Offset(0, 30));
    await g.moveBy(const Offset(0, 300));
    await g.up();
    await tester.pumpAndSettle();
    expect(find.byKey(page), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
