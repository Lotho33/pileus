import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;

import 'package:web/web.dart' as web;

import 'video_caps.dart';

/// What this browser says it can play, asked the way the player will need
/// it: Apple's WebKit plays HLS by itself, everywhere else hls.js feeds the
/// Media Source, which is pickier (MP3 in fMP4 is a no there).
String? webVideoCaps() {
  final nav = web.window.navigator;
  final apple = nav.vendor.contains('Apple');
  final video = web.HTMLVideoElement();
  final source =
      globalContext['MediaSource'] ?? globalContext['ManagedMediaSource'];
  bool plays(String mime) {
    try {
      if (apple) return video.canPlayType(mime) == 'probably';
      if (source == null) return false;
      return (source as JSObject)
          .callMethod<JSBoolean>('isTypeSupported'.toJS, mime.toJS)
          .toDart;
    } catch (_) {
      return false;
    }
  }

  final screen = web.window.screen;
  final side =
      math.min(screen.width, screen.height) * web.window.devicePixelRatio;
  return VideoCaps.fromBrowser(
    userAgent: nav.userAgent,
    plays: plays,
    hdrScreen: web.window.matchMedia('(dynamic-range: high)').matches,
    screenHeight: side.round(),
  );
}
