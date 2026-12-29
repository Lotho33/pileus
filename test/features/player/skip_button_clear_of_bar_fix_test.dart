// TV player: with the controls up, «Salta sigla» covered the time left at the
// end of the bar (Android TV emulator, 12/2026).
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/engine/player_engine.dart';
import 'package:pileus/features/player/presentation/widgets/player_overlay.dart';
import 'package:pileus/features/player/presentation/widgets/player_seek_bar.dart';
import 'package:pileus/features/player/presentation/widgets/skip_intro_button.dart';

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
  Future<void> playOrPause() async {}
  @override
  Future<void> seek(Duration to) async {}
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
  for (final dpr in [2.0, 1.0]) {
    testWidgets('the skip button is clear of the bar, density $dpr',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = dpr;
      addTearDown(tester.view.reset);
      final h = 1080 / dpr, w = 1920 / dpr;
      await tester.pumpWidget(MaterialApp(
        home: Stack(children: [
          Positioned.fill(
            child: PlayerOverlay(
              engine: _FakeEngine(),
              onBack: () {},
              onOpenSettings: () {},
              title: 'Film',
            ),
          ),
          Positioned(
            right: w * 0.025,
            bottom: h * kSkipButtonBottom,
            child: SkipIntroButton(
                label: 'Salta sigla', onSkip: () {}, onDismiss: () {}),
          ),
        ]),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      final skip = tester.getRect(find.byType(SkipIntroButton));
      final bar = tester.getRect(find.byType(PlayerSeekBar));
      expect(skip.bottom, lessThanOrEqualTo(bar.top));
      expect(skip.top, greaterThan(0));
    });
  }
}
