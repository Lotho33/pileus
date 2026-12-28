import 'dart:async';

import 'package:flutter/services.dart';

/// Repeats a held ↑/↓ by the clock, for the remotes and desktops that send no
/// repeats of their own. The host reports the press ([down]); the release is
/// heard from [HardwareKeyboard], wherever the focus is by then: a step can
/// move it (or park it) before the key is up, and a release heard only by the
/// card that had the press was lost — the hold then ran on to the last row.
class HeldArrow {
  HeldArrow({
    required this.initialDelay,
    required this.interval,
    required this.onTick,
  });

  final Duration initialDelay;
  final Duration interval;

  /// One more step; false: there's nowhere left to go, the hold is over.
  final bool Function(LogicalKeyboardKey key) onTick;

  Timer? _timer;
  Timer? _gap;
  LogicalKeyboardKey? _key;

  /// The arrow being held.
  LogicalKeyboardKey? get key => _key;

  void down(LogicalKeyboardKey key) {
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown) {
      return;
    }
    if (_key == null) HardwareKeyboard.instance.addHandler(_onKey);
    _key = key;
    _timer?.cancel();
    _timer = Timer(initialDelay, _tick);
  }

  void up(LogicalKeyboardKey key) {
    if (key == _key) stop();
  }

  /// A repeat of the remote's own: they drive the steps from here on, no
  /// more often than [interval] (some send 20 a second). False: too soon for
  /// a step. A press of its own never asks, so quick taps all count.
  bool repeat() {
    leaveToRepeats();
    if (_gap?.isActive ?? false) return false;
    _gap = Timer(interval, () {});
    return true;
  }

  /// The remote's own repeats drive the steps from here on: only the release
  /// is still waited for.
  void leaveToRepeats() {
    _timer?.cancel();
    _timer = null;
  }

  void stop() {
    leaveToRepeats();
    _gap?.cancel();
    if (_key == null) return;
    _key = null;
    HardwareKeyboard.instance.removeHandler(_onKey);
  }

  bool _onKey(KeyEvent e) {
    if (e is KeyUpEvent) up(e.logicalKey);
    return false;
  }

  void _tick() {
    final key = _key;
    if (key == null) return;
    final go = onTick(key);
    // The step itself may have ended the hold, or begun another.
    if (_key != key) return;
    go ? _timer = Timer(interval, _tick) : stop();
  }
}
