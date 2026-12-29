// TV player: the controls brought back by a pause showed the time they had
// when they were hidden, and a step on the bar started from there (Xiaomi,
// 12/2026).
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/engine/player_engine.dart';
import 'package:pileus/features/player/presentation/widgets/player_overlay.dart';
import 'package:pileus/features/player/presentation/widgets/player_seek_bar.dart';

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
  const old = Duration(minutes: 22, seconds: 4);
  const now = Duration(minutes: 23);
  late _FakeEngine engine;

  Future<void> show(WidgetTester tester, bool active) async {
    await tester.pumpWidget(MaterialApp(
      home: PlayerOverlay(
        engine: engine,
        active: active,
        onBack: () {},
        onOpenSettings: () {},
        title: 'Film',
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
  }

  // Shown at 22:04, hidden while it plays on to 23:00, back in a pause: no
  // further tick.
  Future<void> hideAndPause(WidgetTester tester) async {
    engine = _FakeEngine();
    addTearDown(engine.dispose);
    await show(tester, true);
    engine.tick(old);
    await tester.pump();
    await tester.pump();
    expect(find.text('22:04'), findsOneWidget);
    await show(tester, false);
    engine.tick(now);
    await tester.pump();
    await show(tester, true);
  }

  testWidgets('back in a pause: the time and what is left are the real ones',
      (tester) async {
    await hideAndPause(tester);
    expect(find.text('23:00'), findsOneWidget);
    expect(find.text('-19:00'), findsOneWidget);
  });

  testWidgets('a step on the bar starts from the real position',
      (tester) async {
    await hideAndPause(tester);
    tester
        .widget<PlayerSeekBar>(find.byType(PlayerSeekBar))
        .focusNode
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(seconds: 1));
    expect(engine.sought, [now + const Duration(seconds: 5)]);
    await tester.pump(const Duration(seconds: 2));
  });
}
