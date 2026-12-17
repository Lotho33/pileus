// The hls.js instance media_kit plays through on web (the TV web build),
// capped to the CDN speed mycelium measures. Native: nothing to cap here.
export 'web_hls_cap_stub.dart'
    if (dart.library.js_interop) 'web_hls_cap_web.dart';
