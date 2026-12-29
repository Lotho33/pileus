import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/live_stall_watchdog.dart';

void main() {
  // On the test's own clock (testWidgets' timers and binding.clock): pump()
  // moves both, so a loaded machine changes nothing.
  group('LiveStallWatchdog', () {
    testWidgets(
        'healthy + no buffering: tier1 nudge, then tier2 on the next strike',
        (tester) async {
      var healthy = true;
      var buffering = false;
      var tier1Calls = 0;
      var tier2Calls = 0;

      final watchdog = LiveStallWatchdog(
        now: tester.binding.clock.now,
        isHealthy: () => healthy,
        isBuffering: () => buffering,
        onStallTier1: () => tier1Calls++,
        onStallTier2: () => tier2Calls++,
        checkEvery: const Duration(milliseconds: 20),
        stallThreshold: const Duration(milliseconds: 50),
        bufferingStallThreshold: const Duration(milliseconds: 100),
      );
      addTearDown(watchdog.disarm);

      watchdog.recordProgress();
      watchdog.arm();

      // First strike: past stallThreshold, still under 2 strikes → tier1.
      await tester.pump(const Duration(milliseconds: 80));
      expect(tier1Calls, 1);
      expect(tier2Calls, 0);

      // recordProgress() is reset internally after acting, so the second
      // strike needs another full stallThreshold to elapse.
      await tester.pump(const Duration(milliseconds: 80));
      expect(tier1Calls, 1);
      expect(tier2Calls, 1);
    });

    testWidgets('recordProgress() before the threshold suppresses both tiers',
        (tester) async {
      var tier1Calls = 0;
      var tier2Calls = 0;

      final watchdog = LiveStallWatchdog(
        now: tester.binding.clock.now,
        isHealthy: () => true,
        isBuffering: () => false,
        onStallTier1: () => tier1Calls++,
        onStallTier2: () => tier2Calls++,
        checkEvery: const Duration(milliseconds: 20),
        stallThreshold: const Duration(milliseconds: 60),
      );
      addTearDown(watchdog.disarm);
      watchdog.arm();

      // Keep "resetting the clock" faster than stallThreshold, like a
      // genuinely healthy stream ticking position updates.
      for (var i = 0; i < 5; i++) {
        watchdog.recordProgress();
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(tier1Calls, 0);
      expect(tier2Calls, 0);
    });

    testWidgets('not healthy (e.g. a pending playback error): never fires',
        (tester) async {
      var tier1Calls = 0;
      var tier2Calls = 0;

      final watchdog = LiveStallWatchdog(
        now: tester.binding.clock.now,
        isHealthy: () => false,
        isBuffering: () => false,
        onStallTier1: () => tier1Calls++,
        onStallTier2: () => tier2Calls++,
        checkEvery: const Duration(milliseconds: 20),
        stallThreshold: const Duration(milliseconds: 30),
      );
      addTearDown(watchdog.disarm);
      watchdog.recordProgress();
      watchdog.arm();

      await tester.pump(const Duration(milliseconds: 100));
      expect(tier1Calls, 0);
      expect(tier2Calls, 0);
    });

    testWidgets(
        'stuck buffering past bufferingStallThreshold: goes straight to '
        'tier2, skipping the tier1 nudge entirely — this is the fix for a '
        'live stream that stays in buffering forever never recovering',
        (tester) async {
      var tier1Calls = 0;
      var tier2Calls = 0;

      final watchdog = LiveStallWatchdog(
        now: tester.binding.clock.now,
        isHealthy: () => true,
        isBuffering: () => true,
        onStallTier1: () => tier1Calls++,
        onStallTier2: () => tier2Calls++,
        checkEvery: const Duration(milliseconds: 20),
        // A short stallThreshold that would fire almost immediately if the
        // buffering branch didn't use its own (longer) threshold — proves
        // the buffering path is actually being taken, not the plain one.
        stallThreshold: const Duration(milliseconds: 10),
        bufferingStallThreshold: const Duration(milliseconds: 80),
      );
      addTearDown(watchdog.disarm);
      watchdog.recordProgress();
      watchdog.arm();

      // Still under bufferingStallThreshold: nothing yet, even though it's
      // already well past the (shorter) plain stallThreshold.
      await tester.pump(const Duration(milliseconds: 40));
      expect(tier1Calls, 0);
      expect(tier2Calls, 0);

      // Past bufferingStallThreshold now.
      await tester.pump(const Duration(milliseconds: 60));
      expect(tier1Calls, 0);
      expect(tier2Calls, 1);
    });

    testWidgets('disarm() stops the timer for good', (tester) async {
      var calls = 0;
      final watchdog = LiveStallWatchdog(
        now: tester.binding.clock.now,
        isHealthy: () => true,
        isBuffering: () => false,
        onStallTier1: () => calls++,
        onStallTier2: () => calls++,
        checkEvery: const Duration(milliseconds: 10),
        stallThreshold: const Duration(milliseconds: 20),
      );
      watchdog.recordProgress();
      watchdog.arm();
      watchdog.disarm();

      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, 0);
    });
  });
}
