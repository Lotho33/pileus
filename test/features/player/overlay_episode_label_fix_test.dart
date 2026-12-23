import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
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

Future<void> _pump(WidgetTester tester, String? episodeLabel) async {
  await tester.pumpWidget(MaterialApp(
    home: PlayerOverlay(
      engine: _FakeEngine(),
      onBack: () {},
      onOpenSettings: () {},
      title: 'One Piece',
      // Episode 350 of a series served in blocks of 100: index 49 of the
      // block's 100 episodes.
      episodeIndex: 49,
      episodeCount: 100,
      episodeLabel: episodeLabel,
    ),
  ));
}

void main() {
  testWidgets(
      'the episode line shows the episode\'s own number, not its '
      'position in the list', (tester) async {
    await _pump(tester, 'Ep. 350');

    expect(find.text('Ep. 350'), findsOneWidget);
    expect(find.text('Episodio 50 di 100'), findsNothing);
  });

  testWidgets(
      'falls back to the positional counter when the plugin never '
      'tagged the episode', (tester) async {
    await _pump(tester, null);

    expect(find.text('Episodio 50 di 100'), findsOneWidget);
  });

  testWidgets('an empty label also falls back to the positional counter',
      (tester) async {
    await _pump(tester, '');

    expect(find.text('Episodio 50 di 100'), findsOneWidget);
  });
}
