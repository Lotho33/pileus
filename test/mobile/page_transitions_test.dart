// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/mobile/mobile_transitions.dart';

/// The phone's pages: a short transition, none where animations are off.
void main() {
  tearDown(() {
    uiAnimations = true;
    lowPowerUi = false;
  });

  Future<int> open(WidgetTester tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        navigatorKey: key,
        theme: ThemeData(
            platform: TargetPlatform.android,
            pageTransitionsTheme: PileusPageTransitions.theme),
        home: const Text('prima')));
    key.currentState!
        .push(MaterialPageRoute<void>(builder: (_) => const Text('dopo')));
    await tester.pump();
    var ms = 0;
    while (tester.binding.hasScheduledFrame && ms < 1000) {
      await tester.pump(const Duration(milliseconds: 20));
      ms += 20;
    }
    expect(find.text('dopo'), findsOneWidget);
    return ms;
  }

  testWidgets('short', (tester) async {
    expect(await open(tester), inInclusiveRange(200, 360));
  });
  testWidgets('animations off: at once', (tester) async {
    uiAnimations = false;
    expect(await open(tester), lessThan(60));
  });
  testWidgets('Hardware modesto: at once', (tester) async {
    lowPowerUi = true;
    expect(await open(tester), lessThan(60));
  });
}
