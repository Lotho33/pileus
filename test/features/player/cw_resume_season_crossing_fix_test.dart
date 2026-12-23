// Resuming from "Continua a vedere" left the player stuck on one season.
//
// The CW route extra (continue_watching_launch.dart) carries the episode and
// its parent but no `allSeasonIds`, so PlaybackArgs.allSeasonIds stays `const
// []` for the whole session and playback_screen/view.dart reads the season
// crossing gates from widget.args: at the last episode of that season
// "Prossimo episodio" is hidden (and the remote's NEXT key does nothing),
// while a crossing that does get requested falls out of
// stepToAdjacentSeason(allSeasonIds: []) as null — silently.
//
// The fix: the player backfills the season list from the series' own
// GetDetails once it has rebuilt its episode list (seasonsOfDetails), keeps
// it in state, and steps with that instead. Every step below runs the real
// production code except the `_hasNextEpisode` gate, transcribed from
// playback_screen/view.dart (private State, not mountable in a test).
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/continue_watching_launch.dart';
import 'package:pileus/features/player/episode_nav.dart';
import 'package:pileus/features/player/models/playback_args.dart';
import 'package:pileus/features/player/playback_episode_cache.dart';
import 'package:pileus/features/player/playback_episode_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeClient implements MediaGrpcClient {
  final Map<String, BrowseResponse> byParent;
  final Map<String, DetailsResponse> byMediaId;
  final List<String> browsed = [];
  final List<String> detailsOf = [];
  _FakeClient(this.byParent, this.byMediaId);

  @override
  Future<BrowseResponse> browse(BrowseRequest request) async {
    browsed.add(request.parentId);
    return byParent[request.parentId] ?? BrowseResponse();
  }

  @override
  Future<DetailsResponse> getDetails(DetailsRequest request,
      {bool urgent = false}) async {
    detailsOf.add(request.mediaId);
    return byMediaId[request.mediaId] ?? DetailsResponse();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

EpisodeInfo _ep(String id, String title, int n, int season) => EpisodeInfo(
      id: id,
      title: title,
      episodeNumber: n,
      seasonNumber: season,
    );

/// The last episode of season 1: what the CW card offers after a binge.
const _resumedTitle = 'Episodio 8';

ContinueWatchingItem _cwItem() => const ContinueWatchingItem(
      providerID: 'p',
      playableID: 's1-e8',
      parentID: 'series-1',
      title: _resumedTitle,
      poster: '',
      progressTime: 1200,
      totalTime: 2700,
      showTitle: 'La serie',
      seasonNumber: 1,
      episodeNumber: 8,
    );

/// playback_screen/view.dart's `_hasNextEpisode` (and `_remoteHasNext`),
/// transcribed: past the last entry of the list a season crossing only counts
/// when the season list is known.
bool hasNextEpisode({
  required int episodeIndex,
  required int episodeListLength,
  required List<String> allSeasonIds,
  required int seasonIndex,
}) =>
    episodeIndex < episodeListLength - 1 ||
    (seasonIndex < allSeasonIds.length - 1 && allSeasonIds.isNotEmpty);

Future<MediaRepository> start(Map<String, BrowseResponse> byParent,
    Map<String, DetailsResponse> byMediaId) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  getIt.registerSingleton<MediaGrpcClient>(_FakeClient(byParent, byMediaId));
  return MediaRepository(prefs, AuthInterceptor());
}

Map<String, BrowseResponse> _twoSeasonSeries() => {
      'series-1': BrowseResponse(items: [
        CatalogItem(id: 'dir-1', isDir: true, title: 'Stagione 1'),
        CatalogItem(id: 'dir-2', isDir: true, title: 'Stagione 2'),
      ]),
      'dir-1': BrowseResponse(episodes: [
        for (var n = 1; n <= 8; n++) _ep('s1-e$n', 'Episodio $n', n, 1),
      ]),
      'dir-2': BrowseResponse(episodes: [
        _ep('s2-e1', 'Episodio 1', 1, 2),
        _ep('s2-e2', 'Episodio 2', 2, 2),
      ]),
    };

Map<String, DetailsResponse> _seriesDetails() => {
      'series-1': DetailsResponse(
        series: SeriesDetails(seasons: [
          SeasonInfo(number: 1, label: 'Stagione 1', directoryId: 'dir-1'),
          SeasonInfo(number: 2, label: 'Stagione 2', directoryId: 'dir-2'),
        ]),
      ),
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MediaRepository repo;
  late _FakeClient client;

  Future<void> setUpSeries() async {
    repo = await start(_twoSeasonSeries(), _seriesDetails());
    client = getIt<MediaGrpcClient>() as _FakeClient;
  }

  tearDown(() async {
    clearPlaybackEpisodeCache();
    await getIt.reset();
  });

  test('the CW resume extra carries no seasons at all', () {
    final args = PlaybackArgs.fromExtra(continueWatchingPlayerExtra(_cwItem()),
        pluginId: 'p', mediaId: 's1-e8');
    expect(args.allSeasonIds, isEmpty);
    expect(args.allSeasonLabels, isEmpty);
    expect(args.episodeList, isEmpty);
  });

  test('the rebuilt list stops inside the season it found', () async {
    await setUpSeries();
    final eps = await resolvePlaybackEpisodes(repo,
        pluginId: 'p',
        parentId: 'series-1',
        target: episodeMatchKey(_resumedTitle));
    expect(eps!.map((e) => e.id), [
      's1-e1',
      's1-e2',
      's1-e3',
      's1-e4',
      's1-e5',
      's1-e6',
      's1-e7',
      's1-e8'
    ]);
    // Season 2 is never looked at: nothing in the session knows it exists.
    expect(client.browsed, ['series-1', 'dir-1']);
  });

  test(
      'at the last episode of season 1 "next" is gone, and the crossing '
      'finds nothing', () async {
    await setUpSeries();
    final args = PlaybackArgs.fromExtra(continueWatchingPlayerExtra(_cwItem()),
        pluginId: 'p', mediaId: 's1-e8');
    final eps = await resolvePlaybackEpisodes(repo,
        pluginId: 'p',
        parentId: 'series-1',
        target: episodeMatchKey(_resumedTitle));
    final idx = matchPlaybackEpisode(eps!,
        currentId: 's1-e8', target: episodeMatchKey(_resumedTitle));

    // What the screen shows on the remote and on screen: no "next".
    expect(
        hasNextEpisode(
            episodeIndex: idx,
            episodeListLength: eps.length,
            allSeasonIds: args.allSeasonIds,
            seasonIndex: args.seasonIndex),
        isFalse);
    // And the crossing that auto-advance/skip would request lands nowhere.
    expect(
        await stepToAdjacentSeason(repo,
            pluginId: 'p',
            allSeasonIds: args.allSeasonIds,
            seasonIndex: args.seasonIndex,
            forward: true),
        isNull);
  });

  test(
      'GetDetails fills the seasons the resume left out, and the crossing '
      'reaches season 2', () async {
    await setUpSeries();
    final args = PlaybackArgs.fromExtra(continueWatchingPlayerExtra(_cwItem()),
        pluginId: 'p', mediaId: 's1-e8');
    final eps = await resolvePlaybackEpisodes(repo,
        pluginId: 'p',
        parentId: 'series-1',
        target: episodeMatchKey(_resumedTitle));
    final idx = matchPlaybackEpisode(eps!,
        currentId: 's1-e8', target: episodeMatchKey(_resumedTitle));

    // Same lookup cw_advance.dart's _findNext already does.
    final details = await repo.getDetails('p', args.parentId);
    final seasons =
        seasonsOfDetails(details, currentSeasonNumber: eps[idx].seasonNumber);
    expect(seasons!.ids, ['dir-1', 'dir-2']);
    expect(seasons.labels, ['Stagione 1', 'Stagione 2']);
    expect(seasons.seasonIndex, 0);

    expect(
        hasNextEpisode(
            episodeIndex: idx,
            episodeListLength: eps.length,
            allSeasonIds: seasons.ids,
            seasonIndex: seasons.seasonIndex),
        isTrue);
    final step = await stepToAdjacentSeason(repo,
        pluginId: 'p',
        allSeasonIds: seasons.ids,
        seasonIndex: seasons.seasonIndex,
        forward: true);
    expect(step!.seasonIndex, 1);
    expect(step.episodes.ids, ['s2-e1', 's2-e2']);
    expect(step.episodeIndex, 0);
  });

  test('a resume from the second season stays in the second season', () async {
    await setUpSeries();
    final details = await repo.getDetails('p', 'series-1');
    final seasons = seasonsOfDetails(details, currentSeasonNumber: 2);
    expect(seasons!.seasonIndex, 1);
    // Forward from its last episode there is nothing after: no bogus jump
    // back to season 1.
    expect(
        hasNextEpisode(
            episodeIndex: 1,
            episodeListLength: 2,
            allSeasonIds: seasons.ids,
            seasonIndex: seasons.seasonIndex),
        isFalse);
    expect(
        await stepToAdjacentSeason(repo,
            pluginId: 'p',
            allSeasonIds: seasons.ids,
            seasonIndex: seasons.seasonIndex,
            forward: true),
        isNull);
  });
}
