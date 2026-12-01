import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

// Same key and encoding shared_preferences uses on web ("flutter." prefix,
// JSON value), which is what index.html compares against.
const _key = 'flutter.web.fluidRendering';

bool? webFluidRendering() {
  final scale = globalContext['pileusRenderScale'];
  if (scale == null || !scale.isA<JSObject>()) return null;
  final o = scale as JSObject;
  if (o['adjustable']?.dartify() != true) return null;
  return o['fluid']?.dartify() == true;
}

Future<void> setWebFluidRendering(bool fluid) async {
  web.window.localStorage.setItem(_key, fluid ? 'true' : 'false');
  web.window.location.reload();
}
