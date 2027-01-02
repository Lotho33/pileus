// La rotella del computer: uno scatto arriva alle liste a pezzetti, uno per
// fotogramma, e la somma è lo scatto. Il touchpad passa com'è.
import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/core/smooth_wheel.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding with SmoothWheel {}

void main() {
  _Binding();
  tearDown(() => uiAnimations = true);

  final got = <Offset>[];
  late ScrollController list;

  Future<void> show(WidgetTester t) async {
    got.clear();
    list = ScrollController();
    addTearDown(list.dispose);
    await t.pumpWidget(MaterialApp(
        home: Listener(
            onPointerSignal: (e) =>
                got.add((e as PointerScrollEvent).scrollDelta),
            child: ListView.builder(
                controller: list,
                itemExtent: 100,
                itemCount: 100,
                itemBuilder: (_, i) => Text('$i')))));
  }

  Future<void> wheel(WidgetTester t, double dy,
          {PointerDeviceKind kind = PointerDeviceKind.mouse}) =>
      t.sendEventToBinding(PointerScrollEvent(
          kind: kind,
          position: const Offset(400, 300),
          scrollDelta: Offset(0, dy)));

  Future<void> frames(WidgetTester t, int n) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 8));
    }
  }

  testWidgets('uno scatto, tanti pezzetti: la somma è lo scatto', (t) async {
    await show(t);
    await wheel(t, 120);
    expect(list.offset, 0, reason: 'parte con il fotogramma');
    var before = 0.0, most = 0.0;
    for (var i = 0; i < 21; i++) {
      await frames(t, 1);
      expect(list.offset, greaterThanOrEqualTo(before));
      most = most > list.offset - before ? most : list.offset - before;
      before = list.offset;
    }
    expect(most, lessThan(30), reason: 'nessun salto');
    expect(list.offset, greaterThan(120 * .9), reason: 'in 170 ms circa');
    await t.pumpAndSettle();
    expect(list.offset, moreOrLessEquals(120));
    expect(got.length, greaterThan(10));
    expect(t.binding.hasScheduledFrame, isFalse, reason: 'poi sta ferma');
  });

  testWidgets('tre scatti di fila si sommano, anche a fotogrammi lenti',
      (t) async {
    await show(t);
    for (var i = 0; i < 3; i++) {
      await wheel(t, 120);
      await t.pump(const Duration(milliseconds: 40));
    }
    await t.pumpAndSettle();
    expect(list.offset, moreOrLessEquals(360));
  });

  testWidgets('verso opposto: torna subito indietro', (t) async {
    await show(t);
    list.jumpTo(1000);
    await wheel(t, 240);
    await frames(t, 3);
    final there = list.offset;
    expect(there, inExclusiveRange(1000, 1240));
    await wheel(t, -120);
    await frames(t, 1);
    expect(list.offset, lessThan(there));
    await t.pumpAndSettle();
    expect(list.offset, moreOrLessEquals(there - 120));
  });

  testWidgets('passi piccoli e touchpad: subito, interi', (t) async {
    await show(t);
    await wheel(t, 6);
    expect(list.offset, 6);
    await wheel(t, 90, kind: PointerDeviceKind.trackpad);
    expect(list.offset, 96);
    expect(got, const [Offset(0, 6), Offset(0, 90)]);
    await t.pumpAndSettle();
    expect(list.offset, 96);
  });

  testWidgets('animazioni spente, nell\'app o nel sistema: uno scatto intero',
      (t) async {
    await show(t);
    uiAnimations = false;
    await wheel(t, 120);
    expect(list.offset, 120);
    uiAnimations = true;
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    await wheel(t, 120);
    expect(list.offset, 240);
    expect(got, hasLength(2));
  });

  testWidgets('un clic ferma quel che resta dello scatto', (t) async {
    await show(t);
    await wheel(t, 240);
    await frames(t, 3);
    final there = list.offset;
    await t.tapAt(const Offset(400, 300));
    await t.pumpAndSettle();
    expect(list.offset, there);
  });
}
