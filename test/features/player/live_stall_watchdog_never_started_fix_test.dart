import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/live_stall_watchdog.dart';

void main() {
  // Same hand-driven wall-clock approach as live_stall_watchdog_test.dart:
  // tiny real Durations plus Future.delayed/_waitFor, kept well under
  // flutter_test's default timeout.
  //
  // All of these cover the same hole: arm() used to leave _lastProgressAt
  // null and the tick bailed out on `if (last == null) return;`, while
  // recordProgress() is only ever called from the position listener — and
  // PlayerEngine._emit() only pushes a position that *changed*, with
  // _lastEmittedPos starting at Duration.zero. A stream that never reaches
  // its first frame therefore emits no position at all, the baseline is
  // never set and the watchdog never evaluates the stream: the spinner stays
  // up forever with no tier1, no tier2 and no error.
  group('LiveStallWatchdog before the first frame', () {
    test(
        'stuck buffering with no first frame ever reached still escalates to '
        'tier2 (a fresh resolve) instead of spinning forever', () async {
      var tier1Calls = 0;
      var tier2Calls = 0;

      final watchdog = _watchdog(
        buffering: true,
        onTier1: () => tier1Calls++,
        onTier2: () => tier2Calls++,
      );
      addTearDown(watchdog.disarm);
      // Note: no recordProgress() — exactly the never-started condition.
      watchdog.arm();

      await _waitFor(() => tier2Calls >= 1,
          reason: 'a stream stuck buffering before its first frame must be '
              're-resolved, not left on the spinner forever');
      expect(tier1Calls, 0,
          reason: 'a pause/play nudge is meaningless mid-buffer');
    });

    test(
        'a stream that never even reports buffering (silently idle before '
        'the first frame) is recovered too', () async {
      var tier2Calls = 0;

      final watchdog = _watchdog(
        buffering: false,
        onTier2: () => tier2Calls++,
      );
      addTearDown(watchdog.disarm);
      watchdog.arm();

      await _waitFor(() => tier2Calls >= 1,
          reason: 'no position tick ever arrived, so nothing else can tell '
              'the stream is dead');
    });

    test(
        'the never-started recovery fires at most once — one attempt at a '
        'time, not a re-resolve every interval', () async {
      var tier2Calls = 0;

      final watchdog = _watchdog(
        buffering: true,
        onTier2: () => tier2Calls++,
      );
      addTearDown(watchdog.disarm);
      watchdog.arm();

      await _waitFor(() => tier2Calls == 1,
          reason: 'the first recovery attempt should fire');
      // Several more full pre-first-frame windows go by.
      await Future.delayed(const Duration(milliseconds: 2000));
      expect(tier2Calls, 1);
    });

    test(
        'a slow first frame is not a false positive: nothing fires before '
        'twice bufferingStallThreshold', () async {
      var tier1Calls = 0;
      var tier2Calls = 0;

      final watchdog = _watchdog(
        buffering: true,
        onTier1: () => tier1Calls++,
        onTier2: () => tier2Calls++,
      );
      addTearDown(watchdog.disarm);
      watchdog.arm();

      // Half the pre-first-frame leash: a slow resolve or a cold CDN can
      // legitimately still be working here.
      await Future.delayed(const Duration(milliseconds: 400));
      expect(tier1Calls, 0);
      expect(tier2Calls, 0);
    });

    test(
        'once real progress has been recorded the short thresholds are back '
        '— the longer leash only guards the pre-first-frame window', () async {
      var tier1Calls = 0;
      var tier2Calls = 0;

      // bufferingStallThreshold is long on purpose: if the tick still took
      // the pre-first-frame branch after recordProgress(), the tier1 nudge
      // would be pushed out to twice that and never arrive in time.
      final watchdog = LiveStallWatchdog(
        isHealthy: () => true,
        isBuffering: () => false,
        onStallTier1: () => tier1Calls++,
        onStallTier2: () => tier2Calls++,
        checkEvery: const Duration(milliseconds: 20),
        stallThreshold: const Duration(milliseconds: 40),
        bufferingStallThreshold: const Duration(seconds: 5),
      );
      addTearDown(watchdog.disarm);
      watchdog.recordProgress();
      watchdog.arm();

      await _waitFor(() => tier1Calls == 1,
          reason: 'a stream that is playing but frozen must still get the '
              'tier1 nudge at stallThreshold');
      expect(tier2Calls, 0);
    });

    test(
        'after the never-started recovery, a stream that does start behaves '
        'normally again (the watchdog is not wedged)', () async {
      var tier1Calls = 0;
      var tier2Calls = 0;

      final watchdog = _watchdog(
        buffering: true,
        onTier1: () => tier1Calls++,
        onTier2: () => tier2Calls++,
      );
      addTearDown(watchdog.disarm);
      watchdog.arm();

      await _waitFor(() => tier2Calls == 1,
          reason: 'the never-started stream should be re-resolved once');

      // The re-resolve worked: the first frame lands and position ticks.
      watchdog.recordProgress();
      watchdog.disarm();
      watchdog.arm();
      await _waitFor(() => tier1Calls + tier2Calls >= 2,
          reason: 'a stream that stalls after its first frame must be '
              'recovered by the normal tiers again');
    });
  });
}

LiveStallWatchdog _watchdog({
  required bool buffering,
  required void Function() onTier2,
  void Function()? onTier1,
}) {
  return LiveStallWatchdog(
    isHealthy: () => true,
    isBuffering: () => buffering,
    onStallTier1: onTier1 ?? () {},
    onStallTier2: onTier2,
    checkEvery: const Duration(milliseconds: 20),
    stallThreshold: const Duration(milliseconds: 40),
    bufferingStallThreshold: const Duration(milliseconds: 400),
  );
}

Future<void> _waitFor(bool Function() done,
    {required String reason,
    Duration timeout = const Duration(seconds: 3)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!done() && DateTime.now().isBefore(deadline)) {
    await Future.delayed(const Duration(milliseconds: 5));
  }
  if (!done()) throw StateError('timed out waiting for: $reason');
}
