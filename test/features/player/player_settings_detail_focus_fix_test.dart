import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/engine/player_engine.dart';
import 'package:pileus/features/player/presentation/widgets/player_settings_panel.dart';

// PlayerEngine only has a library-private constructor, so the double
// implements the interface instead of extending it. The panel reads the
// volume/speed bounds and the audio track list, nothing else.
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

Future<void> _pump(WidgetTester tester, _FakeEngine engine) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: PlayerSettingsPanel(
        engine: engine,
        volume: 80,
        onClose: () {},
        onVolumeChanged: (_) {},
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

FocusNode? _focusNodeOf(WidgetTester tester, Finder finder) =>
    Focus.of(tester.element(finder));

/// The option rows are `ListTile`s, and each one's ink response owns a
/// private focus node: the node the panel actually drives has to be read off
/// the row element, not off the row's label.
FocusNode? _focusNodeOfTile(WidgetTester tester, String label) {
  for (final element in find.byType(ListTile).evaluate()) {
    final title = (element.widget as ListTile).title;
    if (title is Text && title.data == label) return Focus.of(element);
  }
  return null;
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  // Two audio tracks so the "Audio" category is offered in the master list.
  _FakeEngine twoAudioTracks() => _FakeEngine()
    ..audioTracks = const [
      MediaTrack(id: 'ita', label: 'Italiano'),
      MediaTrack(id: 'eng', label: 'Inglese'),
    ];

  testWidgets(
      'from the header X of a drill-down list, down re-enters the options '
      'instead of staying stuck on X', (tester) async {
    await _pump(tester, twoAudioTracks());

    expect(FocusManager.instance.primaryFocus,
        _focusNodeOf(tester, find.text('Volume')),
        reason: 'the panel opens on its first row');

    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus,
        _focusNodeOf(tester, find.text('Audio')),
        reason: 'down reaches the Audio row');

    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('Italiano'), findsOneWidget);
    final firstTile = _focusNodeOfTile(tester, 'Italiano');
    expect(FocusManager.instance.primaryFocus, firstTile,
        reason: 'opening Audio lands on its first option');

    final closeFn = _focusNodeOf(tester, find.byIcon(Icons.close_rounded));

    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(FocusManager.instance.primaryFocus,
        _focusNodeOf(tester, find.text('Audio')),
        reason: 'the first up reaches the sub-menu header');

    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(FocusManager.instance.primaryFocus, closeFn,
        reason: 'the second up reaches the X button');

    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus, firstTile,
        reason: 'down from X must hand focus back to the open list — the '
            'master Volume row is off-tree in this view');
  });
}
