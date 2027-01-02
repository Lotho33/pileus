import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'motion.dart';

/// The mouse wheel, smooth: Flutter moves a list by a whole notch in one
/// frame, and the page jumps. Here the notch is handed on in pieces, one a
/// frame, to whatever is under the pointer. Their sum is the notch.
///
/// A touchpad, or a wheel with finer steps, moves by little already: those
/// pass as they are. Nothing in the app listens to the wheel but the lists
/// (StillWatching only notes that someone is there): what wants whole notches,
/// a volume or a zoom, would get the pieces here.
mixin SmoothWheel on GestureBinding, SchedulerBinding {
  /// How fast what is left shrinks: 95% of a notch in some 165 ms.
  static const _tau = 55.0;

  /// The least that is a notch.
  static const _notch = 20.0;

  /// The last notch, for where its pieces go. null: nothing is moving.
  PointerScrollEvent? _wheel;
  Offset _left = Offset.zero;
  Duration? _at;
  bool _sending = false;

  bool get _still =>
      !uiAnimations ||
      platformDispatcher.accessibilityFeatures.disableAnimations;

  @override
  void handlePointerEvent(PointerEvent event) {
    if (_sending ||
        event is! PointerScrollEvent ||
        event.kind != PointerDeviceKind.mouse ||
        event.scrollDelta.distance < _notch ||
        _still) {
      // A click lands on what it was aimed at.
      if (event is PointerDownEvent) _left = Offset.zero;
      super.handlePointerEvent(event);
      return;
    }
    // The other way: what is left of the old one is dropped.
    if (_left.dx * event.scrollDelta.dx < 0 ||
        _left.dy * event.scrollDelta.dy < 0) {
      _left = Offset.zero;
    }
    _left += event.scrollDelta;
    if (_wheel == null) {
      _at = null;
      scheduleFrameCallback(_step);
    }
    _wheel = event;
  }

  void _step(Duration now) {
    final e = _wheel!;
    final ms = _at == null ? 8.0 : (now - _at!).inMicroseconds / 1000;
    _at = now;
    final part =
        _left.distance < 1 ? _left : _left * (1 - math.exp(-ms / _tau));
    _left -= part;
    if (part != Offset.zero) {
      _sending = true;
      try {
        handlePointerEvent(PointerScrollEvent(
            viewId: e.viewId,
            timeStamp: now,
            kind: e.kind,
            device: e.device,
            position: e.position,
            embedderId: e.embedderId,
            scrollDelta: part));
      } finally {
        _sending = false;
      }
    }
    if (_left == Offset.zero) {
      _wheel = null;
    } else {
      scheduleFrameCallback(_step);
    }
  }
}

/// The computer app's binding: in place of WidgetsFlutterBinding, before
/// anything else asks for it.
class SmoothWheelBinding extends WidgetsFlutterBinding with SmoothWheel {}
