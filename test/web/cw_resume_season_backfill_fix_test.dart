@TestOn('browser')
library;

// Web: a "Continua a vedere" resume left the series dead after its last
// episode — no "Prossimo episodio", no season crossing.
//
// The CW route extra (continue_watching_launch.dart) carries the episode and
// its parent but no `allSeasonIds`, and web_playback_screen.dart rebuilt only
// the episode list (resolvePlaybackEpisodes/adoptResolved):
// EpisodeNavState.allSeasonIds stayed `const []` for the whole session. On the
// last episode of that season `_nav.hasNext` is false, so the "Episodio
// successivo" button is never built, the auto-advance tick returns early, and
// a crossing that does get requested falls out of
// stepToAdjacentSeason(allSeasonIds: []) as null — silently. Mobile
// (mobile_playback_screen.dart) and TV (playback_screen/view.dart) already
// backfill the season list from the series' own GetDetails (seasonsOfDetails);
// desktop and web did not.
//
// The test mounts the real WebPlaybackScreen: everything except the <video>
// platform view (which never materialises under the test binding) is
// production code. `directUrl` in the extra only gets PlaybackBloc to
// PlaybackReady without I/O (the CW extra's `streamId` would need a GetStreams
// answer); it does not change what the episode/season backfill sees, which is
// gated on the *absence* of the episode list, not on how the stream opens.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        BrowseResponse,
        CatalogItem,
        DetailsResponse,
        EpisodeInfo,
        ProgressResponse,
        ResolveResponse,
        ResolveStreamEvent,
        SeasonInfo,
        SeriesDetails,
        StreamsResponse;
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/player/continue_watching_launch.dart';
import 'package:pileus/features/player/playback_episode_cache.dart';
import 'package:pileus/web/web_playback_screen.dart';

/// A two-season series, browsed through the repository's own API.
class _FakeRepo implements MediaRepository {
  final List<String> browsed = [];
  final List<String> detailsOf = [];

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    browsed.add(parentId);
    return switch (parentId) {
      'series-1' => BrowseResponse(items: [
          CatalogItem(id: 'dir-1', isDir: true, title: 'Stagione 1'),
          CatalogItem(id: 'dir-2', isDir: true, title: 'Stagione 2'),
        ]),
      'dir-1' => BrowseResponse(episodes: [
          for (var n = 1; n <= 8; n++)
            EpisodeInfo(
                id: 's1-e$n',
                title: 'Episodio $n',
                episodeNumber: n,
                seasonNumber: 1),
        ]),
      'dir-2' => BrowseResponse(episodes: [
          EpisodeInfo(
              id: 's2-e1',
              title: 'Episodio 1',
              episodeNumber: 1,
              seasonNumber: 2),
          EpisodeInfo(
              id: 's2-e2',
              title: 'Episodio 2',
              episodeNumber: 2,
              seasonNumber: 2),
        ]),
      _ => BrowseResponse(),
    };
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
      {bool urgent = false, bool fresh = false}) async {
    detailsOf.add(mediaId);
    return mediaId == 'series-1'
        ? DetailsResponse(
            series: SeriesDetails(seasons: [
              SeasonInfo(number: 1, label: 'Stagione 1', directoryId: 'dir-1'),
              SeasonInfo(number: 2, label: 'Stagione 2', directoryId: 'dir-2'),
            ]),
          )
        : DetailsResponse();
  }

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse();

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
          {double startPositionSec = 0, bool takeOver = false}) =>
      Stream.fromIterable([
        ResolveStreamEvent(
            result: ResolveResponse(
                resolvedUrl: 'http://127.0.0.1:9/files/$streamId.mkv')),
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
  }) async =>
      null;

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<dynamic>.value(null);
}

/// The last episode of season 1: what the CW card offers after a binge.
const _resumedTitle = 'Episodio 8';

Map<String, dynamic> _cwResumeExtra() => {
      ...continueWatchingPlayerExtra(const ContinueWatchingItem(
        providerID: 'plugin-1',
        playableID: 's1-e8',
        parentID: 'series-1',
        title: _resumedTitle,
        poster: '',
        progressTime: 1200,
        totalTime: 2700,
        showTitle: 'La serie',
        seasonNumber: 1,
        episodeNumber: 8,
      )),
      // PlaybackReady with no I/O at all, so the control bar (and therefore
      // the next-episode button) is on screen.
      'directUrl': 'http://127.0.0.1:9/files/s1-e8.mkv',
      'directUrlContainer': 'mkv',
    };

/// Drains the mount: the episode/season backfill's futures and the bloc
/// emission. Alternating a real event-loop turn gets every continuation of the
/// chain through (same note as test/web/language_switch_transition_fix_test).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

Finder get _nextEpisodeButton => find.byTooltip('Episodio successivo');

Future<_FakeRepo> _mount(WidgetTester tester) async {
  final repo = _FakeRepo();
  getIt.registerSingleton<MediaRepository>(repo);
  // Built in the test's own zone, not in setUp: a bloc constructed elsewhere
  // schedules its emissions where the test's FakeAsync never flushes them
  // (same note as test/web/playback_video_ready_fix_test.dart).
  getIt.registerSingleton<PlaybackBloc>(PlaybackBloc(repo));

  await tester.pumpWidget(MaterialApp(
    home: WebPlaybackScreen(
      pluginId: 'plugin-1',
      mediaId: 'media-1',
      extra: _cwResumeExtra(),
    ),
  ));
  return repo;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    clearPlaybackEpisodeCache();
    await getIt.reset();
  });

  testWidgets(
      'web: after a CW resume the season list is filled, so the last episode '
      'of season 1 has a "next"', (tester) async {
    final repo = await _mount(tester);
    await _settle(tester);

    // The rebuild walked the series and landed on season 1 …
    expect(repo.browsed.take(2), ['series-1', 'dir-1']);
    // … and the series' own GetDetails answered the question the resume never
    // carried. Without it allSeasonIds stays empty and hasNext is false.
    expect(repo.detailsOf, contains('series-1'));
    expect(_nextEpisodeButton, findsOneWidget,
        reason: 'a resume on the last episode of a season must still offer '
            '"Episodio successivo" — the crossing target is season 2');
  });

  testWidgets(
      'web: pressing "next" on the last episode of season 1 crosses into '
      'season 2', (tester) async {
    final repo = await _mount(tester);
    await _settle(tester);
    expect(_nextEpisodeButton, findsOneWidget,
        reason: 'the reported path must really have been exercised');

    await tester.tap(_nextEpisodeButton);
    await _settle(tester);

    // Season 2's directory really got browsed: the crossing left season 1.
    expect(repo.browsed, contains('dir-2'));
  });
}
