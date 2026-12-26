import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// Binding for the web entry points that keeps a decoded image reusable
/// when the browser can't decode it a second time.
///
/// CanvasKit decodes with WebCodecs' `ImageDecoder` only on Chromium in a
/// secure context. Anywhere else (the web app over plain http from a LAN
/// address like `http://10.0.0.204:8000/app`, Firefox, Safari, a packaged
/// TV app) the codec is backed by a hidden `<img>` whose `src` the engine
/// clears once the first frame's image is released.
///
/// cached_network_image's MultiImageStreamCompleter asks its codec for a
/// fresh frame every time an image regains a listener, e.g. when a plugin
/// page is shown again. From an emptied `<img>` that frame is blank
/// (`texImage2D: no image` in the console), and it replaces the good one:
/// posters, heroes and logos went empty after switching plugin page and
/// back (found with remote DevTools on a phone). For a still image the
/// first frame is the only frame, so later requests get a clone of it.
class PileusWebBinding extends WidgetsFlutterBinding {
  static bool _created = false;

  static void ensureInitialized() {
    if (_created) return;
    _created = true;
    PileusWebBinding();
  }

  /// The engine's own version decodes the file once just to read its size,
  /// throws that away, decodes it again and then resizes it — and every
  /// poster carries a `memCacheWidth`. Here the first decode is the one that
  /// gets drawn: about half the time per poster in WebKit. Only an image far
  /// larger than asked is shrunk, to keep memory bounded.
  @override
  Future<ui.Codec> instantiateImageCodecWithSize(
    ui.ImmutableBuffer buffer, {
    ui.TargetImageSizeCallback? getTargetSize,
  }) async {
    final codec = await super.instantiateImageCodecWithSize(buffer);
    return stillImageCodec(codec, getTargetSize);
  }
}

/// How much wider than asked a decoded image may be and still be kept as it
/// is: `posterSrc`/`backdropSrc` already pick the smallest size on the server
/// that covers the display, so what arrives is close to the target.
const _keepUpTo = 2;

/// [codec] itself for an animated image; for a still one, a codec that hands
/// out its only frame again and again, shrunk when far larger than asked.
@visibleForTesting
Future<ui.Codec> stillImageCodec(
    ui.Codec codec, ui.TargetImageSizeCallback? getTargetSize) async {
  if (codec.frameCount != 1) return codec;
  final still = _StillImageCodec(codec);
  if (getTargetSize != null) {
    try {
      await still._shrink(getTargetSize);
    } catch (_) {
      still.dispose();
      rethrow;
    }
  }
  return still;
}

/// A single-frame codec that decodes once and hands out clones afterwards.
/// The kept image is released on [dispose], or by the engine's finalizer
/// when the codec is dropped without one (the completer never disposes it).
class _StillImageCodec implements ui.Codec {
  _StillImageCodec(this._inner);

  final ui.Codec _inner;
  ui.FrameInfo? _first;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => _inner.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    final first = _first ??= await _inner.getNextFrame();
    return _Frame(first.duration, first.image.clone());
  }

  Future<void> _shrink(ui.TargetImageSizeCallback getTargetSize) async {
    final first = _first ??= await _inner.getNextFrame();
    final src = first.image;
    final target = getTargetSize(src.width, src.height);
    final scale = math.min(
      (target.width ?? src.width) / src.width,
      (target.height ?? src.height) / src.height,
    );
    if (scale * _keepUpTo >= 1) return;
    final w = math.max(1, (src.width * scale).round());
    final h = math.max(1, (src.height * scale).round());
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      src,
      ui.Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()),
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    try {
      _first = _Frame(first.duration, await picture.toImage(w, h));
    } finally {
      picture.dispose();
    }
    src.dispose();
  }

  @override
  void dispose() {
    _first?.image.dispose();
    _first = null;
    _inner.dispose();
  }
}

class _Frame implements ui.FrameInfo {
  _Frame(this.duration, this.image);

  @override
  final Duration duration;

  @override
  final ui.Image image;
}
