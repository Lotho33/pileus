// Desktop: a "Continua a vedere" resume left the series dead after its last
// episode — no "Prossimo episodio", no season crossing.
//
// The CW route extra (continue_watching_launch.dart) carries the episode and
// its parent but no `allSeasonIds`, and desktop_playback_screen.dart rebuilt
// only the episode list (resolvePlaybackEpisodes/adoptResolved):
// EpisodeNavState.allSeasonIds stayed `const []` for the whole session. On the
// last episode of that season `_nav.hasNext` is false, so the "Episodio
// successivo" control is never built, the auto-advance tick returns early, and
// a crossing that does get requested falls out of
// stepToAdjacentSeason(allSeasonIds: []) as null — silently. Mobile
// (mobile_playback_screen.dart) and TV (playback_screen/view.dart) already
// backfill the season list from the series' own GetDetails (seasonsOfDetails);
// desktop and web did not.
//
// The test mounts the real DesktopPlaybackScreen on a real route: everything
// except the video surface itself is production code. `directUrl` in the extra
// only gets PlaybackBloc to PlaybackReady without I/O (the CW extra's
// `streamId` would need a GetStreams answer); it does not change what the
// episode/season backfill sees, which is gated on the *absence* of the episode
// list, not on how the stream opens.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        BrowseResponse,
        CatalogItem,
        DetailsResponse,
        EpisodeInfo,
        ProgressResponse,
        SeasonInfo,
        SeriesDetails,
        StreamsResponse;
import 'package:pileus/desktop/desktop_playback_screen.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/player/continue_watching_launch.dart';
import 'package:pileus/features/player/playback_episode_cache.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';

/// A two-season series, browsed through the repository's own API.
class _SeriesRepository extends MediaRepository {
  _SeriesRepository(super.prefs, super.interceptor);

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
  void releasePlayback() {}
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

Future<_SeriesRepository> _mount(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final interceptor = AuthInterceptor();
  await getIt.reset();
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerSingleton<AuthInterceptor>(interceptor);
  getIt.registerSingleton<SettingsRepository>(
      SettingsRepository(prefs, interceptor, (_, __) async {}));
  final repo = _SeriesRepository(prefs, interceptor);
  getIt.registerSingleton<MediaRepository>(repo);
  // The player brackets the home's 30s plugin poll (pausePolling in initState,
  // resumePolling in dispose), so the container has to hold one — as it always
  // does in production (core/di/injection.dart). Nothing loads here, so it
  // never arms a timer.
  getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
  // Built in the test's own zone, not in setUp: a bloc constructed elsewhere
  // schedules its emissions where the test's FakeAsync never flushes them
  // (same note as test/web/playback_video_ready_fix_test.dart).
  getIt.registerSingleton<PlaybackBloc>(PlaybackBloc(repo));

  final router = GoRouter(
    initialLocation: '/player',
    routes: [
      GoRoute(
        path: '/player',
        builder: (_, __) => DesktopPlaybackScreen(
          pluginId: 'plugin-1',
          mediaId: 'media-1',
          extra: _cwResumeExtra(),
        ),
      ),
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Text('home placeholder')),
      ),
    ],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  // The player's dispose() resolves getIt<MediaRepository>() (the prefetcher),
  // so the tree has to come down before the container is reset.
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  return repo;
}

/// Drains the mount: the episode/season backfill's futures, the bloc emission
/// and — at kResumeCoverSafetyTimeout (5 s of fake time) — the resume-cover
/// backstop that flips `_started`, without which the control bar (and with it
/// the next-episode button) is never built over the loading overlay.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 14; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

Finder get _nextEpisodeButton => find.byTooltip('Episodio successivo');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    clearPlaybackEpisodeCache();
    await getIt.reset();
  });

  testWidgets(
      'desktop: after a CW resume the season list is filled, so the last '
      'episode of season 1 has a "next"', (tester) async {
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
      'desktop: pressing "next" on the last episode of season 1 '
      'crosses into season 2', (tester) async {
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
