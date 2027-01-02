import 'dart:io';

import 'package:flutter/widgets.dart';

import '../core/smooth_wheel.dart';
import '../core/ui_scale.dart';

/// How much bigger than the window's own units the app draws itself. Set by
/// the Linux runner (linux/runner/display_backend.cc); 1 everywhere else.
final double desktopUiScale =
    parseUiScale(Platform.environment['PILEUS_SCALE']);

/// The Linux and Windows app's binding: smooth wheel, fractional scale.
class DesktopBinding extends WidgetsFlutterBinding with UiScale, SmoothWheel {
  @override
  double get uiScale => desktopUiScale;
}
