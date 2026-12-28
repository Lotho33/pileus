// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../core/motion.dart';
import '../core/perf_profile.dart' show lowPowerUi;
import '../core/theme/app_theme.dart';

/// Every page of the phone app on Android: the system's own transition and
/// back gesture, shorter (Flutter's is 450 ms, two whole pages fading and
/// sliding), over the app's background instead of the lighter panel colour,
/// which showed as a flash. Animations off or "Hardware modesto": at once.
class PileusPageTransitions extends PredictiveBackPageTransitionsBuilder {
  const PileusPageTransitions() : super(fallbackColor: AppTheme.bg);

  @override
  Duration get transitionDuration =>
      lowPowerUi || !uiAnimations ? Duration.zero : _length;
  static const _length = Duration(milliseconds: 300);

  static const theme = PageTransitionsTheme(builders: {
    TargetPlatform.android: PileusPageTransitions(),
    TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
  });
}
