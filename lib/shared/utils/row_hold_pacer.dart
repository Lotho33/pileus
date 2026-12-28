import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Marks a TV row (a home carousel, the live row, Continue Watching): a held
/// ←/→ inside it moves one card per [RowHoldPacer.paceFor] at most, as
/// pileus-vega's CarouselRow (HOLD_STEP_MS). The remote's own repeat (about
/// 20 a second on Android boxes) raced through the row faster than the eye
/// could follow. A fresh press always moves at once.
class RowHoldPaced extends StatelessWidget {
  final Widget child;
  RowHoldPaced({super.key, required this.child}) {
    RowHoldPacer._install();
  }

  @override
  Widget build(BuildContext context) => child;
}

/// The pace of a held ←/→ in a [RowHoldPaced] row. A HardwareKeyboard
/// handler sees every ←/→ before focus dispatch (the focused card changes
/// on every step, so no card can count time itself) and decides whether
/// this one may step; the rows' own step functions ask [mayStep]. (A
/// HardwareKeyboard handler can't swallow the event: Flutter still hands
/// it to the focused widget.)
class RowHoldPacer {
  RowHoldPacer._();

  /// The pace of a row of posters.
  static const step = Duration(milliseconds: 170);

  // Card and gap of a row of posters, over the width of the screen.
  static const _posterStride = 276 / 1920;

  /// The time a row takes for a step of [stride] px: about the same speed
  /// whatever its cards are (a Top 10's slots are nearly twice a poster, live
  /// cards are wide), but wide ones never crawl, small ones never flicker by.
  static Duration paceFor(double stride, double screenWidth) => Duration(
      milliseconds:
          (step.inMilliseconds * stride / (_posterStride * screenWidth))
              .clamp(150, 320)
              .round());

  // Longer than any real repeat interval: a KeyDown this soon after the
  // last event of the same key, with no KeyUp between, is a held key
  // reported as a KeyDown cascade (some boxes never send KeyRepeatEvent).
  static const _cascade = Duration(milliseconds: 220);

  static bool _installed = false;
  static final _clock = Stopwatch()..start();

  /// The time, for tests: theirs doesn't pass by itself.
  @visibleForTesting
  static Duration Function() now = () => _clock.elapsed;

  // The ←/→ being handled, until the row it is for has asked.
  static (LogicalKeyboardKey, bool)? _asked;
  static bool _answer = true;

  /// Whether the ←/→ being handled now may move a card, in a row going at
  /// [pace].
  static bool mayStep([Duration pace = step]) {
    final e = _asked;
    if (e != null) {
      _asked = null;
      _answer = _step(e.$2, now(), pace);
    }
    return _answer;
  }

  static bool _held = false;
  static Duration? _interval;
  static Duration _pace = step;

  /// ←/→ is being held down.
  static bool get held {
    final last = _lastEvent;
    return _held && _heldKey != null && last != null && now() - last < _cascade;
  }

  /// The time between the last two steps of the hold (a remote's repeats
  /// don't fall on the pace asked for).
  static Duration get interval => _interval ?? _pace;
  static LogicalKeyboardKey? _heldKey;
  static Duration? _lastEvent;
  static Duration? _lastStep;

  static void _install() {
    if (_installed) return;
    _installed = true;
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  static bool _onKey(KeyEvent e) {
    final k = e.logicalKey;
    if (k != LogicalKeyboardKey.arrowLeft &&
        k != LogicalKeyboardKey.arrowRight) {
      return false;
    }
    if (e is KeyUpEvent) {
      if (_heldKey == k) _heldKey = null;
      _asked = null;
      return false;
    }
    // The clock, not e.timeStamp: on Android a repeat can carry its key's
    // down time, so every repeat looked 0 ms after the last step.
    _asked = (k, _see(k, e is KeyRepeatEvent, now()));
    return false;
  }

  /// Whether this ←/→ event may move a card now (exposed for tests).
  @visibleForTesting
  static bool allow(LogicalKeyboardKey k, bool isRepeat, Duration t,
          [Duration pace = step]) =>
      _step(_see(k, isRepeat, t), t, pace);

  // Whether it is a held key's.
  static bool _see(LogicalKeyboardKey k, bool isRepeat, Duration t) {
    final last = _lastEvent;
    _held = isRepeat || (_heldKey == k && last != null && t - last < _cascade);
    _heldKey = k;
    _lastEvent = t;
    return _held;
  }

  static bool _step(bool held, Duration t, Duration pace) {
    final last = _lastStep;
    if (held && last != null && t - last < pace) return false;
    _pace = pace;
    // The first repeat comes after the remote's own delay, no pace at all.
    _interval = held && _heldSteps > 0 && last != null
        ? _between(t - last, pace, pace * 2)
        : null;
    _heldSteps = held ? _heldSteps + 1 : 0;
    _lastStep = t;
    return true;
  }

  static int _heldSteps = 0;
  static Duration _between(Duration d, Duration min, Duration max) => d < min
      ? min
      : d > max
          ? max
          : d;

  @visibleForTesting
  static void reset() {
    // The test binding drops the handlers between one test and the next.
    if (_installed) {
      HardwareKeyboard.instance.removeHandler(_onKey);
      HardwareKeyboard.instance.addHandler(_onKey);
    }
    _asked = null;
    _answer = true;
    _held = false;
    _interval = null;
    _heldSteps = 0;
    now = () => _clock.elapsed;
    _heldKey = null;
    _lastEvent = null;
    _lastStep = null;
  }
}
