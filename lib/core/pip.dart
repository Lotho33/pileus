import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show ValueNotifier, kIsWeb;
import 'package:flutter/services.dart';

/// Picture-in-picture for the phone player (native half: android/app/src/
/// mobile/kotlin/.../Pip.kt). The player says when PiP is wanted — a video
/// is actually playing — and hides its controls while [active]. A no-op
/// everywhere but the Android mobile flavor.
class Pip {
  Pip._();

  static const _channel = MethodChannel('pileus/pip');

  /// True while the app is shown in the PiP window.
  static final active = ValueNotifier<bool>(false);

  /// The window's buttons, as action names — see [actions]. Set by the player
  /// while it is on screen.
  static void Function(String action)? onAction;

  /// The window's buttons for a stream: "rewind" (−10 s), "toggle"
  /// (play/pause), "forward" (+10 s) — or "mute" alone for a live one, which
  /// has no timeline to seek and no pause worth making. Never empty: with no
  /// buttons of its own Android may put the system media-session commands
  /// (pause, previous, next) there instead. The mute button's icon and label
  /// ("Disattiva audio" / "Attiva audio") follow the `muted` flag of
  /// [setEligible], picked on the native side.
  static List<String> actions({required bool live}) => live
      ? const <String>['mute']
      : const <String>['rewind', 'toggle', 'forward'];

  static bool get _enabled =>
      !kIsWeb && Platform.isAndroid && appFlavor == 'mobile';

  static String? _last;

  /// Call once from main_mobile.dart.
  static void init() {
    if (!_enabled) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pipChanged') active.value = call.arguments == true;
      if (call.method == 'pipAction' && call.arguments is String) {
        onAction?.call(call.arguments as String);
      }
    });
  }

  /// Whether leaving the app now should keep the video in a PiP window.
  /// [width]/[height]: the video's proportions (16:9 when unknown).
  /// [playing]: the window's middle button shows pause (true) or play.
  /// [live]: a live stream, whose window carries the mute button alone (see
  /// [actions]). [muted]: its audio is off, so that button turns it back on.
  /// Cheap to call on every player tick: an unchanged request isn't resent.
  static void setEligible(bool eligible,
      {int width = 16,
      int height = 9,
      bool playing = true,
      bool live = false,
      bool muted = false}) {
    if (!_enabled) return;
    final key = '$eligible:$width:$height:$playing:$live:$muted';
    if (key == _last) return;
    _last = key;
    unawaited(_channel.invokeMethod('setEligible', {
      'eligible': eligible,
      'width': width,
      'height': height,
      'playing': playing,
      'live': live,
      'muted': muted,
    }).catchError((Object _) => null));
  }
}
