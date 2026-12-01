import 'web_render_scale_io.dart'
    if (dart.library.js_interop) 'web_render_scale_web.dart' as impl;

/// The web build's touch-screen rendering resolution ("Resa fluida"), set up
/// by web/index.html before the engine starts — see the comment there for
/// the measurements. Null where there's nothing to choose: native builds,
/// mouse-driven browsers, screens at 1.5× or less.
bool? webFluidRendering() => impl.webFluidRendering();

/// Stores the choice (index.html reads it at the next start) and reloads the
/// page so it applies: the engine reads the pixel ratio only at start-up.
Future<void> setWebFluidRendering(bool fluid) =>
    impl.setWebFluidRendering(fluid);
