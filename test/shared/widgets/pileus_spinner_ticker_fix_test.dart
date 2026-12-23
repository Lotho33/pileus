// Regression: the low-power spinner (_SteppedSpinner, see
// lib/shared/widgets/pileus_spinner.dart) drove its steps from a
// Timer.periodic that ignored TickerMode, so a spinner inside a hidden page
// kept calling setState() ~12×/s forever. Two places hide pages exactly the
// way TickerMode is meant to freeze them: home_view.dart wraps every
// non-active plugin page in Offstage + TickerMode(enabled: false), and
// Overlay wraps a route sitting under an opaque one (the /player screen) in
// TickerMode(enabled: false) too.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/shared/widgets/pileus_spinner.dart';

// The angle the spinner's arc is currently turned to — one step per
// Timer.periodic tick, so a frozen angle means no tick landed. Read through
// `dynamic`: the painter class is private to the library under test. Scoped
// to the spinner (MaterialApp's own debug banner is a CustomPaint too) and
// with skipOffstage off, since the whole point is the hidden subtree.
double _angle(WidgetTester tester) => (tester
        .widget<CustomPaint>(find.descendant(
            of: find.byType(PileusSpinner, skipOffstage: false),
            matching: find.byType(CustomPaint, skipOffstage: false),
            skipOffstage: false))
        .painter! as dynamic)
    .startAngle as double;

// Mounts the spinner, lets the 220 ms fade-in finish plus the first 83 ms
// steps land, and returns nothing — the caller samples the painter after it.
Future<void> _mount(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(MaterialApp(home: child));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  tearDown(() => lowPowerUi = false);

  testWidgets('a visible stepped spinner keeps stepping', (tester) async {
    lowPowerUi = true;
    await _mount(tester, const PileusSpinner(size: 40));
    final before = _angle(tester);
    await tester.pump(const Duration(milliseconds: 500)); // ~6 steps
    expect(_angle(tester), isNot(before),
        reason:
            'the low-power spinner must keep turning while it is on screen');
  });

  testWidgets('a spinner hidden by Offstage + TickerMode stops stepping',
      (tester) async {
    lowPowerUi = true;
    await _mount(
      tester,
      const Offstage(
        offstage: true,
        child: TickerMode(
          enabled: false,
          child: PileusSpinner(size: 40),
        ),
      ),
    );
    // 500 ms ≈ 6 of the 12 steps: far from the ~1 s a full turn takes, so a
    // spinner that is still ticking cannot land back on the same angle.
    final before = _angle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(_angle(tester), before,
        reason: 'a spinner the app has hidden must not repaint 12×/s');
  });

  testWidgets('a spinner on a route covered by an opaque route stops stepping',
      (tester) async {
    lowPowerUi = true;
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      home: const Scaffold(body: Center(child: PileusSpinner(size: 40))),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    navKey.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('player')),
    ));
    // Small steps: one big pump only moves the clock, it does not pump frames,
    // so the route transition would not run and the Overlay would not have
    // flipped the covered entry's TickerMode off yet.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    final before = _angle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(_angle(tester), before,
        reason: 'the page under the player must not repaint while covered');
  });
}
