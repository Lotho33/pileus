/// Central "Animazioni" switch — one flag, one helper, every animation in
/// the interface reads it.
///
/// Set once at startup from `SettingsRepository.getUiAnimations()` (each
/// main_*.dart entrypoint), and again by the "Animazioni" toggle in
/// Preferenze. Same shape and reasoning as `lowPowerUi` in perf_profile.dart:
/// a plain mutable global, because `AppScale.focusDuration` is static and
/// dozens of leaf widgets read it — threading it through `BuildContext`
/// everywhere would be far more churn than it's worth for a value that only
/// changes when the user flips one setting.
///
/// On from the start, but for the TV interface in a browser or on a desktop
/// (see SettingsRepository.getUiAnimations). The flag is per device.
///
/// With "Hardware modesto" only what scrolls still moves: [motionDuration]
/// and [motionScrollTo] are for that, `AppScale.motion` for everything else
/// (fades, zooms, pages coming in).
library;

import 'package:flutter/widgets.dart' show Curve, Curves, ScrollPosition;

/// False while the interface should move instantly: every transition, fade,
/// scale and scroll lands on its end value in the frame it is asked for.
/// Navigation, focus and hit-testing are untouched — only durations go to
/// zero, so nothing is skipped or disabled.
bool uiAnimations = true;

/// How long an animation should run: [Duration.zero] while animations are
/// off, `d` otherwise.
///
/// Safe for anything driven by an `AnimationController` (`AnimatedOpacity`,
/// `AnimatedSwitcher`, `AnimatedPositioned`, `FadeTransition`,
/// `TweenAnimationBuilder`, `Image`'s fade-in, ...): Flutter snaps straight
/// to the end value instead of starting a ticker. NOT safe for
/// `ScrollPosition.animateTo` — Flutter's `DrivenScrollActivity` asserts a
/// positive duration; use [motionScrollTo] there.
Duration motionDuration(Duration d) => uiAnimations ? d : Duration.zero;

/// [ScrollPosition.animateTo] with the switch applied: the scroll view jumps
/// to [to] instead of gliding when animations are off.
Future<void> motionScrollTo(
  ScrollPosition position,
  double to, {
  required Duration duration,
  Curve curve = Curves.easeOut,
}) {
  if (!uiAnimations) {
    position.jumpTo(to);
    return Future.value();
  }
  return position.animateTo(to, duration: duration, curve: curve);
}
