@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/generated/media.pb.dart'
    show
        ProgressResponse,
        ResolveResponse,
        ResolveStreamEvent,
        StreamSource,
        StreamsResponse;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/shared/player/player_loading_backdrop.dart';
import 'package:pileus/web/web_playback_screen.dart';

/// The player builds its `<video>` through an `HtmlElementView`, whose element
/// only exists inside the platform-view registry — hand it a real one instead
/// (dart:ui_web's test-only override) so the screen's own listeners and its
/// `_video` are wired to an element this test can drive.
class _FakeRegistry extends ui_web.PlatformViewRegistry {
  final Object element;
  _FakeRegistry(this.element);

  @override
  Object getViewById(int viewId) => element;
}

/// Every Continue Watching write the player made, as (cwId, position seconds).
class _CwWrite {
  const _CwWrite(this.mediaId, this.seconds);
  final String mediaId;
  final int seconds;
}

class _FakeRepo implements MediaRepository {
  static final italian = StreamSource(id: 'it', label: 'Italiano');
  static final english = StreamSource(id: 'en', label: 'Inglese');

  final writes = <_CwWrite>[];
  // The language switch's own resolve: left open on purpose — the window this
  // test cares about is the one *before* the new stream reports ready.
  final _held = StreamController<ResolveStreamEvent>.broadcast();

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: [italian, english]);

  @override
  Stream<ResolveStreamEvent> resolveStream(
    String pluginId,
    String streamId, {
    double startPositionSec = 0,
    bool takeOver = false,
  }) =>
      streamId == english.id
          ? _held.stream
          : Stream.fromIterable([
              ResolveStreamEvent(
                  result: ResolveResponse(
                      resolvedUrl: 'https://cdn.invalid/$streamId.mp4')),
            ]);

  @override
  Future<void> releasePlayback() async {}

  @override
  Future<ProgressResponse?> updateProgress({
    required String pluginId,
    required String mediaId,
    required Duration position,
    Duration totalDuration = Duration.zero,
    String parentId = '',
    String title = '',
    String showTitle = '',
    String poster = '',
    double rating = 0.0,
    List<String> genres = const [],
    String plot = '',
    int year = 0,
    int seasonNumber = 0,
    int episodeNumber = 0,
    bool queueOffline = true,
    bool replay = false,
  }) async {
    writes.add(_CwWrite(mediaId, position.inSeconds));
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();

  /// Ends the held resolve. Never awaited: its `done` only reaches the bloc
  /// on the next pump, so awaiting `close()` here would wait for that pump.
  void closeHeld() => unawaited(_held.close());
}

/// A `<video>` that reports a position and a duration without ever loading
/// anything (no decodable media in the test browser): `duration` and
/// `currentTime` are stubbed, `src` is inert so attaching a URL raises no
/// real 'error', and `pause` is counted — a stubbed element is `paused` from
/// the start, so only the call count tells "the outgoing stream was stopped".
class _StubVideo {
  _StubVideo() {
    el = web.document.createElement('video') as web.HTMLVideoElement;
    var pos = 0.0;
    final object = globalContext['Object']! as JSObject;
    void stub(String prop, JSFunction get, [JSFunction? set]) =>
        object.callMethod(
            'defineProperty'.toJS,
            el,
            prop.toJS,
            <String, JSAny?>{
              'get': get,
              if (set != null) 'set': set,
              'configurable': true.toJS,
            }.jsify());

    stub(
        'currentTime',
        (() => pos.toJS).toJS,
        ((JSAny? v) {
          pos = v.isA<JSNumber>() ? (v! as JSNumber).toDartDouble : 0;
        }).toJS);
    stub('duration', (() => 120.0.toJS).toJS);
    stub('src', (() => ''.toJS).toJS, (() {}.toJS));
    stub(
        'pause',
        (() => (() {
              pauses++;
            }).toJS as JSAny).toJS);
  }

  late final web.HTMLVideoElement el;
  int pauses = 0;

  set position(double seconds) => el.currentTime = seconds;
}

/// The black cover over the `<video>`, up until the first frame.
double _coverOpacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(find.byWidgetPredicate(
        (w) => w is AnimatedOpacity && w.child is PlayerLoadingBackdrop))
    .opacity;

/// Runs the player's async steps to completion. `tester.pump()` alone flushes
/// the fake clock's microtasks but not every continuation of the bloc/screen
/// chain — alternating a real event-loop turn gets them all through.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

void main() {
  late _FakeRepo repo;
  late _StubVideo video;

  setUp(getIt.reset);

  tearDown(() {
    repo.closeHeld();
    ui_web.debugOverridePlatformViewRegistry(null);
    getIt.reset();
  });

  testWidgets(
      'cambio lingua: il <video> vecchio viene fermato e i tick stali non '
      'contano come primo frame', (tester) async {
    video = _StubVideo();
    // The bloc is built here, inside the test body, so its own async steps
    // run on the clock this test controls.
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerSingleton<PlaybackBloc>(PlaybackBloc(repo));
    ui_web.debugOverridePlatformViewRegistry(_FakeRegistry(video.el));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views, (call) async => null);

    await tester.pumpWidget(const MaterialApp(
      home: WebPlaybackScreen(
        pluginId: 'p1',
        mediaId: 'm1',
        extra: {'sourceLabel': 'Italiano', 'title': 'Film'},
      ),
    ));
    // The platform view hands the element over, the bloc resolves the Italian
    // stream, then the language list lands.
    await _settle(tester);
    final menu = tester.widget<PopupMenuButton<StreamSource>>(
        find.byType(PopupMenuButton<StreamSource>));

    // Playing: the stale tick below lands on a stream that is really going.
    video.position = 30;
    video.el.dispatchEvent(web.Event('timeupdate'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(_coverOpacity(tester), 0.0,
        reason: 'il cover è già stato alzato dal primo frame');

    final pausesBefore = video.pauses;
    menu.onSelected!(_FakeRepo.english);
    await tester.pump();
    expect(_coverOpacity(tester), 1.0,
        reason: 'il cambio lingua riabbassa il cover fino al nuovo stream');

    // The outgoing stream keeps emitting 'timeupdate' until the new one is
    // ready — that tick must not be read as this title's first frame.
    video.el.dispatchEvent(web.Event('timeupdate'));
    await tester.pump();
    expect(_coverOpacity(tester), 1.0,
        reason:
            'un tick dello stream vecchio non deve alzare il "primo frame"');

    expect(video.pauses, greaterThan(pausesBefore),
        reason: 'il cambio lingua ferma il <video> dello stream vecchio');

    // 15s heartbeat: no Continue Watching write may go out under the new
    // stream id while the old one's position is still the one on screen.
    await tester.pump(const Duration(seconds: 16));
    expect(repo.writes.where((w) => w.mediaId == _FakeRepo.english.id), isEmpty,
        reason: 'la posizione dello stream vecchio non va salvata sotto il '
            'nuovo stream id');

    // End the resolve that is still waiting on the held stream, so its 30s
    // timeout timer doesn't outlive the test.
    repo.closeHeld();
    await tester.pump();
    await tester.pump();
  });
}
