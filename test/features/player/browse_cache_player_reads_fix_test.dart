// The player re-reads season directories the repository already cached.
//
// MediaRepository.browse only consults _browseCache/_browseInFlight when the
// caller asks for it (`cache: true`): without it every call goes straight to
// the RPC. The title's details screen loads a season with cache: true, but
// every read on the playback path — resolvePlaybackEpisodes' walk,
// loadSeasonEpisodes and cw_advance's flat-series fallback — did not, so
// opening a series, pressing Play and then crossing a season asked the plugin
// for the very same directory again and again. Those are static series
// directories, not live feeds, and each one is a sequential RPC the user waits
// for behind the player's "loading" spinner.
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/cw_advance.dart';
import 'package:pileus/features/player/episode_nav.dart';
import 'package:pileus/features/player/playback_episode_cache.dart';
import 'package:pileus/features/player/playback_episode_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeClient implements MediaGrpcClient {
  final Map<String, BrowseResponse> byParent;
  final List<String> browsed = [];
  _FakeClient(this.byParent);

  @override
  Future<BrowseResponse> browse(BrowseRequest request) async {
    browsed.add(request.parentId);
    return byParent[request.parentId] ?? BrowseResponse();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Real browse (and so the real cache); only the two RPCs the flat-series
/// advance path also needs are stubbed here.
class _Repo extends MediaRepository {
  _Repo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  DetailsResponse details = DetailsResponse();
  final List<String> deleted = [];

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      details;

  @override
  Future<bool> deleteProgress({
    required String providerID,
    required String playableID,
    bool queueOffline = true,
  }) async {
    deleted.add(playableID);
    return true;
  }
}

EpisodeInfo _ep(String id, String title, int n, int season) =>
    EpisodeInfo(id: id, title: title, episodeNumber: n, seasonNumber: season);

Future<MediaRepository> start(Map<String, BrowseResponse> byParent) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  getIt.registerSingleton<MediaGrpcClient>(_FakeClient(byParent));
  return MediaRepository(prefs, AuthInterceptor());
}

_FakeClient _client() => getIt<MediaGrpcClient>() as _FakeClient;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    clearPlaybackEpisodeCache();
    await getIt.reset();
  });

  test('the season the details screen cached is not asked again by the player',
      () async {
    final repo = await start({
      's1': BrowseResponse(
          episodes: [_ep('a-1', 'Uno', 1, 1), _ep('a-2', 'Due', 2, 1)]),
    });

    // 1. The title's details screen loads season 1.
    await repo.browse('p', 's1', '', cache: true);
    // 2. The player crosses into that same season.
    final eps = await loadSeasonEpisodes(repo, 'p', 's1');

    expect(eps!.titles, ['Uno', 'Due']);
    expect(_client().browsed, ['s1']);
  });

  test('the resume walk reuses the season the details screen cached', () async {
    final repo = await start({
      'series-1': BrowseResponse(items: [
        CatalogItem(id: 's1', isDir: true),
        CatalogItem(id: 's2', isDir: true),
      ]),
      's1': BrowseResponse(
          episodes: [_ep('a-1', 'Uno', 1, 1), _ep('a-2', 'Due', 2, 1)]),
      's2': BrowseResponse(
          episodes: [_ep('b-1', 'Tre', 1, 2), _ep('b-2', 'Quattro', 2, 2)]),
    });

    // The details screen already cached the season holding the playing title.
    await repo.browse('p', 's1', '', cache: true);
    final eps = await resolvePlaybackEpisodes(repo,
        pluginId: 'p', parentId: 'series-1', target: episodeMatchKey('Uno'));

    expect(eps!.map((e) => e.id), ['a-1', 'a-2']);
    // One browse for the series and none for 's1': the walk stops at the first
    // season holding the title, and that season is already in the cache.
    expect(_client().browsed, ['s1', 'series-1']);
  });

  test('the flat-series advance reuses the list Play already built', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<MediaGrpcClient>(_FakeClient({
      'show': BrowseResponse(
          episodes: [_ep('e1', 'Uno', 1, 1), _ep('e2', 'Due', 2, 1)]),
    }));
    final repo = _Repo(prefs);
    // A series whose details list no season directory: its episodes sit right
    // under it, so cw_advance reads that directory again.
    repo.details = DetailsResponse(
        series: SeriesDetails(seasons: [SeasonInfo(number: 1)]));

    // Play rebuilds the episode list around the playing episode.
    final eps = await resolvePlaybackEpisodes(repo,
        pluginId: 'p', parentId: 'show', target: episodeMatchKey('Due'));
    expect(eps!.map((e) => e.id), ['e1', 'e2']);

    // The last episode ends: the row goes, off the same directory.
    final done = await tryAdvanceContinueWatching(
        repo,
        CwAdvanceRequest(
          pluginId: 'p',
          seriesId: 'show',
          currentCwId: 'stream-xyz',
          currentTitle: episodeMatchKey('Due'),
          seasonNumber: 1,
          episodeNumber: 2,
        ));

    expect(done, true);
    expect(repo.deleted, ['stream-xyz']);
    expect(_client().browsed, ['show']);
  });
}
