// TV player: OK on «+10» made the video load, the button could not hold the
// focus meanwhile and play/pause got it: the next OK paused (Android TV
// emulator, 12/2026).
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/engine/player_engine.dart';
import 'package:pileus/features/player/presentation/widgets/player_overlay.dart';

// PlayerEngine only has a library-private constructor, so the double
// implements the interface instead of extending it. The overlay reads
// position/duration and the three streams, nothing else.
class _FakeEngine implements PlayerEngine {
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();

  @override
  Duration position = Duration.zero;
  @override
  Duration duration = const Duration(minutes: 42);
  @override
  bool playing = false;
  @override
  bool buffering = false;
  @override
  double bufferedPercent = 0;
  @override
  double volume = 100;
  @override
  double maxVolume = 100;
  @override
  double speed = 1;
  @override
  Size? videoSize = const Size(1280, 720);
  @override
  void Function(String)? onError;
  @override
  VoidCallback? onVideoFrozen;

  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Stream<Duration> get durationStream => _durations.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;

  @override
  List<MediaTrack> audioTracks = const [];
  @override
  MediaTrack? activeAudioTrack;
  @override
  List<MediaTrack> subtitleTracks = const [];
  @override
  MediaTrack? activeSubtitleTrack;
  @override
  List<MediaTrack> videoTracks = const [];
  @override
  MediaTrack? activeVideoTrack;

  @override
  Future<void> initialize(PlayerSubtitleStyle subtitleStyle,
      {required bool isLive, required int bufferSeconds}) async {}
  @override
  Future<void> open(String url,
      {required Map<String, String> headers,
      Duration? startPosition,
      StreamFormat format = StreamFormat.auto}) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> playOrPause() async => toggled++;
  int toggled = 0;
  @override
  Future<void> seek(Duration to) async => sought.add(to);
  final sought = <Duration>[];

  void tick(Duration to) => _positions.add(position = to);
  @override
  Future<void> setVolume(double percent) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> applySpeed() async {}
  @override
  Future<void> selectAudioTrack(MediaTrack track) async {}
  @override
  Future<void> selectSubtitleTrack(MediaTrack? track) async {}
  @override
  Future<void> selectVideoTrack(MediaTrack track) async {}
  @override
  Widget buildView() => const SizedBox.shrink();

  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
  @override
  void notifyListeners() {}
  @override
  bool get hasListeners => false;
  @override
  void dispose() {
    _positions.close();
    _durations.close();
    _playing.close();
  }
}

void main() {
  for (final (label, key, step) in [
    ('+10', LogicalKeyboardKey.arrowRight, 10),
    ('−10', LogicalKeyboardKey.arrowLeft, -10),
  ]) {
    testWidgets('OK twice on $label skips twice', (tester) async {
      final engine = _FakeEngine()..position = const Duration(minutes: 5);
      addTearDown(engine.dispose);
      final overlay = GlobalKey<PlayerOverlayState>();
      Future<void> show({required bool loading}) async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerOverlay(
            key: overlay,
            engine: engine,
            loading: loading,
            onBack: () {},
            onOpenSettings: () {},
            title: 'Film',
          ),
        ));
        await tester.pump(const Duration(milliseconds: 300));
      }

      await show(loading: false);
      overlay.currentState!.requestInitialFocus();
      await tester.pump();
      await tester.sendKeyEvent(key);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      expect(engine.sought, hasLength(1));
      // It loads: a press now does nothing at all.
      await show(loading: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      expect(engine.sought, hasLength(1));
      // It plays again.
      await show(loading: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      expect(engine.toggled, 0);
      expect(engine.sought, [
        Duration(minutes: 5, seconds: step),
        Duration(minutes: 5, seconds: 2 * step),
      ]);
      await tester.pump(const Duration(seconds: 2));
    });
  }
}
