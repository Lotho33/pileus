// ignore_for_file: implementation_imports
import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:better_player_plus/src/subtitles/better_player_subtitles_drawer.dart';
import 'package:better_player_plus/src/subtitles/better_player_subtitle.dart';
import 'package:better_player_plus/src/video_player/video_player.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
// The drawer builds these, so the probe needs the type; the package comes in
// transitively through better_player_plus.
// ignore: depend_on_referenced_packages
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';

/// `BetterPlayer` keeps `BetterPlayerSubtitlesDrawer` mounted inside the
/// video's `RepaintBoundary`, and its `_updateState()` listener runs on every
/// `videoPlayerController` notification (~7/s on Android). It called
/// `setState()` unconditionally, so with subtitles off the video layer was
/// dirtied 7 times per second for nothing, and with a cue on screen every tick
/// re-scanned `subtitlesLines` and rebuilt both `HtmlWidget`s (outline + fill)
/// for the very same subtitle.
///
/// A drawer build always constructs a fresh `Column`, and a cue build always
/// constructs two fresh `HtmlWidget`s, so counting distinct widget instances
/// mounted under the drawer counts the builds it performed.
const Duration _tick = Duration(milliseconds: 140);
const Duration _duration = Duration(minutes: 10);

BetterPlayerSubtitle _cue(String start, String end, String text) {
  final BetterPlayerSubtitle subtitle =
      BetterPlayerSubtitle('$start --> $end\n$text', true);
  expect(subtitle.start, isNotNull, reason: 'probe subtitle did not parse');
  expect(subtitle.end, isNotNull, reason: 'probe subtitle did not parse');
  return subtitle;
}

BetterPlayerController _controller(List<BetterPlayerSubtitle> cues) {
  final BetterPlayerController controller =
      BetterPlayerController(const BetterPlayerConfiguration());
  // autoCreate: false keeps the native channel out of the probe; the drawer
  // only reads `value` and listens to the notifications.
  controller.videoPlayerController = VideoPlayerController(autoCreate: false);
  controller.subtitlesLines = cues;
  return controller;
}

Future<void> _mount(
  WidgetTester tester,
  BetterPlayerController controller,
) async {
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: BetterPlayerSubtitlesDrawer(
          subtitles: controller.subtitlesLines,
          betterPlayerController: controller,
          playerVisibilityStream: StreamController<bool>.broadcast().stream,
        ),
      ),
    ),
  );
}

void _tickTo(BetterPlayerController controller, Duration position) {
  controller.videoPlayerController!.value =
      VideoPlayerValue(duration: _duration, position: position);
}

Finder _inDrawer(Finder matching) => find.descendant(
      of: find.byType(BetterPlayerSubtitlesDrawer),
      matching: matching,
    );

/// Counts how often the widgets mounted under the drawer get replaced. A
/// rebuilt drawer always mounts brand new widget instances, while a drawer that
/// was not rebuilt keeps the very same instances in its elements.
class _RebuildCounter {
  _RebuildCounter(this._drawerWidgets);

  final Finder _drawerWidgets;
  final Map<Element, Object> _mounted = <Element, Object>{};
  int builds = 0;

  /// Records what is mounted now without counting it.
  void seed() {
    for (final Element element in _drawerWidgets.evaluate()) {
      _mounted[element] = element.widget;
    }
  }

  void count() {
    for (final MapEntry<Element, Object> entry in _snapshot().entries) {
      if (_mounted[entry.key] != entry.value) {
        builds++;
      }
    }
    _mounted
      ..clear()
      ..addAll(_snapshot());
  }

  Map<Element, Object> _snapshot() {
    final Map<Element, Object> snapshot = <Element, Object>{};
    for (final Element element in _drawerWidgets.evaluate()) {
      snapshot[element] = element.widget;
    }
    return snapshot;
  }
}

Set<String> _renderedSubtitleTexts() => _inDrawer(find.byType(HtmlWidget))
    .evaluate()
    .map((Element element) => (element.widget as HtmlWidget).html)
    .toSet();

void main() {
  testWidgets('subtitles off: position ticks leave the drawer alone',
      (tester) async {
    final BetterPlayerController controller = _controller(const []);
    await _mount(tester, controller);

    final _RebuildCounter drawerBuilds =
        _RebuildCounter(_inDrawer(find.byType(Column)));
    final _RebuildCounter htmlWidgets =
        _RebuildCounter(_inDrawer(find.byType(HtmlWidget)));
    drawerBuilds.seed();
    htmlWidgets.seed();
    for (var tick = 1; tick <= 20; tick++) {
      _tickTo(controller, _tick * tick);
      await tester.pump(_tick);
      drawerBuilds.count();
      htmlWidgets.count();
    }

    expect(
      drawerBuilds.builds,
      0,
      reason: 'no cue is active, so 20 position ticks must not rebuild the '
          'drawer inside the video RepaintBoundary (found ${drawerBuilds.builds})',
    );
    expect(htmlWidgets.builds, 0);
  });

  testWidgets('unchanged cue: ticks on the same line rebuild the drawer once',
      (tester) async {
    final BetterPlayerSubtitle cue =
        _cue('00:00:01.000', '00:00:06.000', 'Hello');
    final BetterPlayerController controller = _controller([cue]);
    await _mount(tester, controller);

    final _RebuildCounter drawerBuilds =
        _RebuildCounter(_inDrawer(find.byType(Column)));
    final _RebuildCounter htmlWidgets =
        _RebuildCounter(_inDrawer(find.byType(HtmlWidget)));
    drawerBuilds.seed();
    htmlWidgets.seed();
    for (var tick = 1; tick <= 15; tick++) {
      _tickTo(
        controller,
        const Duration(seconds: 1) + _tick * tick,
      );
      await tester.pump(_tick);
      drawerBuilds.count();
      htmlWidgets.count();
    }

    expect(
      drawerBuilds.builds,
      1,
      reason: 'only the tick that turned the cue on may rebuild the drawer, '
          'the other 14 keep the same line on screen',
    );
    expect(
      htmlWidgets.builds,
      2,
      reason: 'the cue is built once: outline + fill',
    );
    expect(_renderedSubtitleTexts(), {'Hello'});
  });

  testWidgets('cue change: the new line is still rendered', (tester) async {
    final BetterPlayerController controller = _controller([
      _cue('00:00:01.000', '00:00:03.000', 'Hello'),
      _cue('00:00:04.000', '00:00:06.000', 'World'),
    ]);
    await _mount(tester, controller);

    final _RebuildCounter drawerBuilds =
        _RebuildCounter(_inDrawer(find.byType(Column)));
    drawerBuilds.seed();

    _tickTo(controller, const Duration(seconds: 2));
    await tester.pump(_tick);
    drawerBuilds.count();
    expect(_renderedSubtitleTexts(), {'Hello'});

    _tickTo(controller, const Duration(seconds: 5));
    await tester.pump(_tick);
    drawerBuilds.count();
    expect(
      drawerBuilds.builds,
      2,
      reason: 'a cue switch must rebuild the drawer',
    );
    expect(_renderedSubtitleTexts(), {'World'});
  });

  testWidgets('a track removed while paused leaves the screen', (tester) async {
    final controller =
        _controller([_cue('00:00:01.000', '00:00:06.000', 'Hello')]);
    late StateSetter rebuild;
    await tester.pumpWidget(StatefulBuilder(builder: (_, setState) {
      rebuild = setState;
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: BetterPlayerSubtitlesDrawer(
            subtitles: controller.subtitlesLines,
            betterPlayerController: controller,
            playerVisibilityStream: const Stream<bool>.empty(),
          ),
        ),
      );
    }));
    _tickTo(controller, const Duration(seconds: 2));
    await tester.pump(_tick);
    expect(_renderedSubtitleTexts(), {'Hello'});

    // What setupSubtitleSource(none) does: the lines go and the player rebuilds.
    // Paused, no position tick follows.
    controller.subtitlesLines.clear();
    rebuild(() {});
    await tester.pump(_tick);
    expect(_renderedSubtitleTexts(), isEmpty);
  });
}
