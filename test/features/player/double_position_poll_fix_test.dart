// ignore_for_file: implementation_imports
import 'dart:async';

import 'package:better_player_plus/src/configuration/better_player_buffering_configuration.dart';
import 'package:better_player_plus/src/video_player/video_player.dart';
import 'package:better_player_plus/src/video_player/video_player_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

/// While playing, `VideoPlayerController`'s 300 ms timer asked the platform
/// for two things: `getPosition` *and* `getAbsolutePosition` (on Android the
/// second one also allocates a `Timeline.Window()` on the main thread), even
/// though `absolutePosition` is read by nothing in lib/ nor by the fork.
///
/// Worse, `_updatePosition` then assigned `value` twice for that single tick
/// and `VideoPlayerValue` has no `==` override, so `ValueNotifier` fired
/// `notifyListeners` twice per tick: every listener of the controller
/// (PlayerEngine's per-frame listener, the overlay, better_player's own
/// controller) ran twice for one position change.
class _SpyPlatform extends VideoPlayerPlatform {
  final StreamController<VideoEvent> _events =
      StreamController<VideoEvent>.broadcast();

  int positionCalls = 0;
  int absolutePositionCalls = 0;

  void emitInitialized(Duration duration) {
    _events.add(
      VideoEvent(
          eventType: VideoEventType.initialized,
          key: 'spy',
          duration: duration),
    );
  }

  @override
  Future<void> init() async {}

  @override
  Future<void> dispose(int? textureId) async {}

  @override
  Future<void> setDataSource(int? textureId, DataSource dataSource) async {}

  @override
  Future<int?> create(
          {BetterPlayerBufferingConfiguration? bufferingConfiguration}) async =>
      1;

  @override
  Stream<VideoEvent> videoEventsFor(int? textureId) => _events.stream;

  @override
  Future<void> play(int? textureId) async {}

  @override
  Future<void> pause(int? textureId) async {}

  @override
  Future<void> setLooping(int? textureId, bool looping) async {}

  @override
  Future<void> setVolume(int? textureId, double volume) async {}

  @override
  Future<Duration> getPosition(int? textureId) async {
    positionCalls++;
    // Always advancing, like a real decoder.
    return Duration(milliseconds: 1000 * positionCalls);
  }

  @override
  Future<DateTime?> getAbsolutePosition(int? textureId) async {
    absolutePositionCalls++;
    return DateTime.fromMillisecondsSinceEpoch(
        1700000000000 + absolutePositionCalls);
  }
}

void main() {
  testWidgets('one position poll and one notification per tick',
      (tester) async {
    // video_player.dart reads VideoPlayerPlatform.instance once, into a
    // top-level final: it must be installed before the first controller.
    final platform = _SpyPlatform();
    VideoPlayerPlatform.instance = platform;

    final controller = VideoPlayerController();
    unawaited(controller.setNetworkDataSource('https://example.com/v.mp4'));
    await tester.pump();
    platform.emitInitialized(const Duration(minutes: 10));
    await tester.pump();
    await controller.play();
    await tester.pump();

    var notifications = 0;
    controller.addListener(() => notifications++);

    // Four 300 ms ticks of the polling timer.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }

    // The timer really ran, and the position really kept being polled.
    expect(platform.positionCalls, greaterThanOrEqualTo(4));
    expect(controller.value.position, greaterThan(Duration.zero));

    // Half of its IPC was for a value nothing reads…
    expect(
      platform.absolutePositionCalls,
      0,
      reason: 'absolutePosition is read nowhere in lib/, so polling it '
          'doubles the per-tick MethodChannel traffic',
    );
    // …and every listener was woken once per field written, not once per tick.
    expect(
      notifications,
      platform.positionCalls,
      reason: 'a tick that moved the position must notify the listeners '
          'once, not once per assigned field',
    );

    // The on-demand getter (EXT-X-PROGRAM-DATE-TIME) still works.
    expect(await controller.absolutePosition, isNotNull);

    unawaited(controller.dispose());
    await tester.pump();
    await tester.pump();
  });
}
