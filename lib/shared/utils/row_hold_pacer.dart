import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Marks a TV row (a home carousel, the live row, Continue Watching): a held
/// ←/→ inside it moves one card per [RowHoldPacer.step] at most, as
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

  static const step = Duration(milliseconds: 170);

  // Longer than any real repeat interval: a KeyDown this soon after the
  // last event of the same key, with no KeyUp between, is a held key
  // reported as a KeyDown cascade (some boxes never send KeyRepeatEvent).
  static const _cascade = Duration(milliseconds: 220);

  static bool _installed = false;
  static final _clock = Stopwatch()..start();
  static bool _mayStep = true;

  /// Whether the ←/→ being handled now may move a card.
  static bool get mayStep => _mayStep;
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
      return false;
    }
    // The clock, not e.timeStamp: on Android a repeat can carry its key's
    // down time, so every repeat looked 0 ms after the last step.
    _mayStep = allow(k, e is KeyRepeatEvent, _clock.elapsed);
    return false;
  }

  /// Whether this ←/→ event may move a card now (exposed for tests).
  @visibleForTesting
  static bool allow(LogicalKeyboardKey k, bool isRepeat, Duration t) {
    final last = _lastEvent;
    final held =
        isRepeat || (_heldKey == k && last != null && t - last < _cascade);
    _heldKey = k;
    _lastEvent = t;
    final lastStep = _lastStep;
    if (held && lastStep != null && t - lastStep < step) return false;
    _lastStep = t;
    return true;
  }

  @visibleForTesting
  static void reset() {
    _mayStep = true;
    _heldKey = null;
    _lastEvent = null;
    _lastStep = null;
  }
}
