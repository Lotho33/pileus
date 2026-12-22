// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/core/theme/app_scale.dart';

/// The "Animazioni (BETA)" switch: with it off every duration the interface
/// asks for collapses to zero, and a scroll jumps instead of gliding.
void main() {
  late bool savedAnimations;

  setUp(() => savedAnimations = uiAnimations);

  // Module-level global: every test starts from a known state and leaves the
  // process as it found it, or the next file in the run inherits the flip.
  tearDown(() => uiAnimations = savedAnimations);

  group('motionDuration', () {
    test('passes the duration through while animations are on', () {
      uiAnimations = true;
      expect(
        motionDuration(const Duration(milliseconds: 200)),
        const Duration(milliseconds: 200),
      );
    });

    test('collapses to zero while animations are off', () {
      uiAnimations = false;
      expect(motionDuration(const Duration(milliseconds: 200)), Duration.zero);
      // Callers hand it a const: the result must not depend on the argument.
      expect(motionDuration(const Duration(seconds: 2)), Duration.zero);
    });
  });

  group('AppScale.focusDuration', () {
    test('is the 150ms focus easing while animations are on', () {
      uiAnimations = true;
      expect(AppScale.focusDuration, const Duration(milliseconds: 150));
    });

    test('is zero while animations are off, so every focus scale snaps', () {
      uiAnimations = false;
      expect(AppScale.focusDuration, Duration.zero);
    });
  });

  // AnimatedOpacity / AnimatedSwitcher / FadeTransition all drive one
  // AnimationController, which at Duration.zero snaps to the target instead of
  // starting a ticker. TweenAnimationBuilder is the readable way to see the
  // value land.
  testWidgets(
      'an implicit animation lands on its end value in one frame when off',
      (t) async {
    uiAnimations = false;
    final seen = <double>[];
    await t.pumpWidget(_TweenApp(on: false, seen: seen));
    await t.pumpWidget(_TweenApp(on: true, seen: seen));
    // One frame is enough: no easing frames are spent, nothing left pending.
    await t.pump();
    expect(seen.last, 1.0);
  });

  testWidgets('the same animation still eases while it is on (control)',
      (t) async {
    uiAnimations = true;
    final seen = <double>[];
    await t.pumpWidget(_TweenApp(on: false, seen: seen));
    await t.pumpWidget(_TweenApp(on: true, seen: seen));
    // Mid-flight the controller has started, so the value is not yet 1.
    await t.pump(const Duration(milliseconds: 10));
    expect(seen.last, lessThan(1.0));
    await t.pumpAndSettle();
    expect(seen.last, 1.0);
  });

  testWidgets(
      'a row scroll jumps to its target with the switch off and glides with it on',
      (t) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    Widget app() => MaterialApp(
          home: Scaffold(
            body: ListView.builder(
              controller: controller,
              itemCount: 40,
              itemBuilder: (_, i) => SizedBox(height: 50, child: Text('$i')),
            ),
          ),
        );

    // Off: motionScrollTo must not hand Duration.zero to animateTo — Flutter's
    // DrivenScrollActivity asserts a positive duration, so that would throw in
    // debug. It jumps instead, in the same frame.
    uiAnimations = false;
    await t.pumpWidget(app());
    motionScrollTo(controller.position, 300,
        duration: motionDuration(const Duration(milliseconds: 280)));
    expect(controller.position.pixels, 300);

    // On: the same call glides, so the switch changes the motion, not the end.
    // The flight is not awaited here: its future only completes once the fake
    // clock advances, which is what the pumps below do.
    uiAnimations = true;
    controller.jumpTo(0);
    await t.pump();
    motionScrollTo(controller.position, 300,
        duration: motionDuration(const Duration(milliseconds: 280)));
    await t.pump(const Duration(milliseconds: 10));
    expect(controller.position.pixels, lessThan(300));
    await t.pumpAndSettle();
    expect(controller.position.pixels, 300);
  });
}

class _TweenApp extends StatelessWidget {
  final bool on;
  // Every value the tween rendered, in order — the test reads the last one.
  final List<double> seen;
  const _TweenApp({required this.on, required this.seen});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: on ? 1 : 0),
          duration: motionDuration(const Duration(milliseconds: 300)),
          builder: (_, value, __) {
            seen.add(value);
            return Text(value.toStringAsFixed(3));
          },
        ),
      ),
    );
  }
}
