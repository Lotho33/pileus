import 'package:flutter/animation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/core/theme/app_scale.dart';

/// Hardware modesto is the essential mode: no focus zoom, no small effects.
void main() {
  tearDown(() => lowPowerUi = false);

  test('normal: focus zoom and effects keep their values', () {
    lowPowerUi = false;
    expect(AppScale.focusScaleCard, 1.07);
    expect(AppScale.zoom(1.05), 1.05);
    expect(AppScale.focusDuration, const Duration(milliseconds: 150));
    expect(AppScale.motion(const Duration(milliseconds: 200)),
        const Duration(milliseconds: 200));
    expect(AppScale.dialogAnimation, isNull);
  });

  test('hardware modesto: no zoom, everything at once', () {
    lowPowerUi = true;
    expect(AppScale.focusScaleCard, 1.0);
    expect(AppScale.focusScaleIcon, 1.0);
    expect(AppScale.zoom(1.05), 1.0);
    expect(AppScale.focusDuration, Duration.zero);
    expect(AppScale.motion(const Duration(milliseconds: 200)), Duration.zero);
    expect(AppScale.dialogAnimation, AnimationStyle.noAnimation);
  });
}
