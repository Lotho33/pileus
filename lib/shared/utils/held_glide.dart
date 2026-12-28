import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../core/motion.dart';
import 'row_hold_pacer.dart';

/// The way of a row while an arrow is held down: it goes on at one speed and
/// only brakes where it stops. (A glide per card, each easing out, went up to
/// twice the speed and down again at every card.)
///
/// Each step aims a little further than the row gets before the next one, so
/// a repeat coming late finds it still moving; with no next step (the key
/// let go, the end of the row) it brakes over the last part.
class HeldGlide extends Simulation {
  /// From [from], moving at [velocity] px/s, to [to]. A step is [stride] px
  /// every [interval].
  factory HeldGlide(double from, double to,
      {required double velocity,
      required double stride,
      required Duration interval}) {
    final dir = to < from ? -1.0 : 1.0;
    final dist = (to - from).abs();
    final secs = interval.inMicroseconds / 1e6;
    final pace = stride / secs;
    // Never much faster than the steps: a row left behind (more cards came,
    // the margin it had lost at the end is back) catches up bit by bit.
    final v = (dist / (_ahead * secs)).clamp(pace * .3, pace * 1.15);
    final from0 = math.max(0.0, velocity * dir);
    final brake = math.min(stride * _brake, dist);
    var shift = (v - from0).abs() * _settle / pace;
    var shiftPx = (from0 + v) / 2 * shift;
    if (shiftPx > dist - brake) {
      shiftPx = dist - brake;
      shift = 2 * shiftPx / (from0 + v);
    }
    return HeldGlide._(from, to, dir, from0, v, shift, shiftPx,
        (dist - brake - shiftPx) / v, brake);
  }

  HeldGlide._(this.from, this.to, this._dir, this._v0, this._v, this._shift,
      this._shiftPx, this._cruise, this._brakePx);

  /// How far a step aims, in steps; and what of a card it brakes over.
  static const _ahead = 1.3, _brake = .3;

  /// Seconds to go from still to the steps' pace.
  static const _settle = .15;

  final double from, to, _dir, _v0, _v, _shift, _shiftPx, _cruise, _brakePx;

  double get _brakeSecs => 2 * _brakePx / _v;
  double get duration => _shift + _cruise + _brakeSecs;

  @override
  double x(double time) {
    if (time >= duration) return to;
    double d;
    if (time < _shift) {
      d = _v0 * time + (_v - _v0) * time * time / (2 * _shift);
    } else if (time < _shift + _cruise) {
      d = _shiftPx + _v * (time - _shift);
    } else {
      final left = 1 - (time - _shift - _cruise) / _brakeSecs;
      return to - _dir * _brakePx * left * left;
    }
    return from + _dir * d;
  }

  @override
  double dx(double time) {
    if (time >= duration) return 0;
    if (time < _shift) return _dir * (_v0 + (_v - _v0) * time / _shift);
    final t = time - _shift - _cruise;
    return _dir * (t < 0 ? _v : _v * (1 - t / _brakeSecs));
  }

  @override
  bool isDone(double time) => time >= duration;
}

/// Slides a TV row to [offset] when it changes: a press eases there, a held
/// arrow goes at one speed ([HeldGlide]).
class RowGlide extends StatefulWidget {
  final double offset;

  /// From one card to the next (a Top 10's slot holds the number too).
  final double stride;

  /// A press's glide.
  final Duration duration;
  final Widget child;
  const RowGlide(
      {super.key,
      required this.offset,
      required this.stride,
      required this.child,
      this.duration = const Duration(milliseconds: 260)});

  @override
  State<RowGlide> createState() => _RowGlideState();
}

class _RowGlideState extends State<RowGlide>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  late final _x = ValueNotifier(widget.offset);
  // A frame that took longer (cards being built, a cover decoded) moves the
  // row as much as one this long: it waits a moment instead of leaping.
  static const _longest = .05;
  Simulation? _way;
  double _t = 0;
  Duration _last = Duration.zero;

  @override
  void didUpdateWidget(RowGlide old) {
    super.didUpdateWidget(old);
    if (old.offset == widget.offset) return;
    // Another size of card is no movement.
    if (!uiAnimations || (old.stride - widget.stride).abs() > .5) {
      _ticker.stop();
      _way = null;
      _x.value = widget.offset;
      return;
    }
    _way = RowHoldPacer.held
        ? HeldGlide(_x.value, widget.offset,
            velocity: _way?.dx(_t) ?? 0,
            stride: widget.stride,
            interval: RowHoldPacer.interval)
        : _Ease(_x.value, widget.offset, widget.duration);
    _t = 0;
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration now) {
    _t += math.min((now - _last).inMicroseconds / 1e6, _longest);
    _last = now;
    final way = _way!;
    _x.value = way.x(_t);
    if (way.isDone(_t)) {
      _way = null;
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _x.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: _x,
        builder: (_, x, child) =>
            Transform.translate(offset: Offset(-x, 0), child: child),
        child: widget.child,
      );
}

/// A press: easeOutCubic, as every glide of the interface.
class _Ease extends Simulation {
  _Ease(this.from, this.to, Duration d) : _secs = d.inMicroseconds / 1e6;
  final double from, to, _secs;

  @override
  double x(double time) =>
      from +
      (to - from) *
          Curves.easeOutCubic.transform((time / _secs).clamp(0.0, 1.0));

  @override
  double dx(double time) => time >= _secs
      ? 0
      : (x(math.min(time + .001, _secs)) - x(math.max(time - .001, 0))) / .002;

  @override
  bool isDone(double time) => time >= _secs;
}

/// The same for a list that scrolls: [s] goes to [to] at the pace of a held
/// arrow.
void holdScrollTo(ScrollController s, double to,
    {required double stride, required Duration interval}) {
  final p = s.position;
  if (p is! ScrollPositionWithSingleContext) {
    p.jumpTo(to);
    return;
  }
  p.beginActivity(_HeldScroll(
      p,
      HeldGlide(p.pixels, to,
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          velocity: p.activity?.velocity ?? 0,
          stride: stride,
          interval: interval),
      p.context.vsync,
      false));
}

class _HeldScroll extends BallisticScrollActivity {
  _HeldScroll(
      super.delegate, super.simulation, super.vsync, super.shouldIgnorePointer);

  // More rows below (a page came in) don't change where it is going.
  @override
  void resetActivity() {}
  @override
  void applyNewDimensions() {}
}
