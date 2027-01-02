import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Draws the whole app [uiScale] times bigger, at the window's own pixels:
/// under X11 GTK only knows whole scales, so on a 120% screen the app has to
/// add the 1.2 itself (linux/runner/display_backend.cc says when and how
/// much).
///
/// The scale is part of the pixel ratio the whole framework works with —
/// layout, painting, pointer — not a transform around the app: one would put
/// dragged list rows in the wrong place. Text and images come out sharp. The
/// app's [MediaQuery] comes from the window: wrap it in [UiScaleMedia].
mixin UiScale on GestureBinding, RendererBinding {
  double get uiScale;

  final _events = <PointerEvent>[];

  @override
  void initInstances() {
    super.initInstances();
    if (uiScale != 1) platformDispatcher.onPointerDataPacket = _onPacket;
  }

  @override
  ViewConfiguration createViewConfigurationFor(RenderView renderView) {
    final c = super.createViewConfigurationFor(renderView);
    if (uiScale == 1) return c;
    final view = renderView.flutterView;
    final physical =
        BoxConstraints.fromViewConstraints(view.physicalConstraints);
    final ratio = view.devicePixelRatio * uiScale;
    return ViewConfiguration(
        physicalConstraints: physical,
        logicalConstraints: physical / ratio,
        devicePixelRatio: ratio);
  }

  // GestureBinding's own, with our pixel ratio.
  void _onPacket(ui.PointerDataPacket packet) {
    try {
      _events.addAll(PointerEventConverter.expand(packet.data, (id) {
        final ratio = platformDispatcher.view(id: id)?.devicePixelRatio;
        return ratio == null ? null : ratio * uiScale;
      }).map(_wheel));
      if (!locked) _flush();
    } catch (error, stack) {
      FlutterError.reportError(FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'ui scale',
          context: ErrorDescription('while handling a pointer data packet')));
    }
  }

  /// A notch stays as long as at scale 1: it isn't a distance on the screen.
  PointerEvent _wheel(PointerEvent e) => e is! PointerScrollEvent
      ? e
      : PointerScrollEvent(
          viewId: e.viewId,
          timeStamp: e.timeStamp,
          kind: e.kind,
          device: e.device,
          position: e.position,
          scrollDelta: e.scrollDelta * uiScale,
          embedderId: e.embedderId);

  void _flush() {
    while (_events.isNotEmpty) {
      handlePointerEvent(_events.removeAt(0));
    }
  }

  @override
  void unlocked() {
    super.unlocked();
    _flush();
  }
}

/// The window's [MediaQuery] as [UiScale] draws it. Around the whole app.
class UiScaleMedia extends StatelessWidget {
  final double scale;
  final Widget child;
  const UiScaleMedia({super.key, required this.scale, required this.child});

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return MediaQuery(
        data: mq.copyWith(
            size: mq.size / scale,
            devicePixelRatio: mq.devicePixelRatio * scale),
        child: child);
  }
}

/// PILEUS_SCALE, 1 when missing or senseless.
double parseUiScale(String? value) {
  final v = double.tryParse(value ?? '') ?? 1;
  return v >= .5 && v <= 4 ? v : 1;
}
