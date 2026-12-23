import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/live_stall_watchdog.dart';

void main() {
  // Same hand-driven wall-clock approach as live_stall_watchdog_test.dart:
  // tiny real Durations plus Future.delayed, kept well under flutter_test's
  // default timeout.
  group('LiveStallWatchdog strike accounting', () {
    test(
        'a stall that recovered and stalled again must be tier1 again, not '
        'escalated to tier2 — real progress drops the strike count back, '
        'same as the TV player\'s _onPosition (_stallStrikes = 0)', () async {
      var tier1Calls = 0;
      var tier2Calls = 0;

      final watchdog = LiveStallWatchdog(
        isHealthy: () => true,
        isBuffering: () => false,
        onStallTier1: () => tier1Calls++,
        onStallTier2: () => tier2Calls++,
        checkEvery: const Duration(milliseconds: 20),
        stallThreshold: const Duration(milliseconds: 80),
      );
      addTearDown(watchdog.disarm);

      // First stall: "playing" but frozen past stallThreshold → tier1 nudge.
      watchdog.recordProgress();
      watchdog.arm();
      await _waitFor(() => tier1Calls == 1,
          reason: 'the first stall should reach the tier1 nudge');
      expect(tier2Calls, 0);

      // The stream recovers: the engine reports real position movement well
      // past a stallThreshold, so nothing may fire during this window.
      final recoveredBy = DateTime.now().add(const Duration(milliseconds: 260));
      while (DateTime.now().isBefore(recoveredBy)) {
        watchdog.recordProgress();
        await Future.delayed(const Duration(milliseconds: 20));
      }
      expect(tier1Calls, 1);
      expect(tier2Calls, 0);

      // It stalls again from a clean state: the gentlest tier once more,
      // never a full re-resolve.
      await _waitFor(() => tier1Calls + tier2Calls >= 2,
          reason: 'the second stall should recover the stream again');
      expect(tier2Calls, 0,
          reason: 'a stream that recovered and stalled again must not jump '
              'straight to a full re-resolve (tier2)');
      expect(tier1Calls, 2);

      watchdog.disarm();
    });
  });
}

Future<void> _waitFor(bool Function() done, {required String reason}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!done() && DateTime.now().isBefore(deadline)) {
    await Future.delayed(const Duration(milliseconds: 5));
  }
  if (!done()) throw StateError('timed out waiting for: $reason');
}
