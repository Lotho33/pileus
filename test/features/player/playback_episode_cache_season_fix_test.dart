// The prev/next episode cache is keyed on the series but holds ONE season.
//
// resolvePlaybackEpisodes walks a series' season directories and stops at the
// first one holding the playing episode, then stores that single season under
// `"$pluginId $parentId"` — a key that says nothing about the season. So a
// second resume from another season of the same series in the same session is
// answered from the cache with the *first* season's list, with no browse at
// all: matchPlaybackEpisode then returns -1, _applyResolvedEpisodes bails out
// and the player keeps no prev/next, no auto-advance and a blank S/E badge for
// the whole episode (mobile_playback_screen.dart, playback_screen/view.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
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

EpisodeInfo _ep(String id, String title, int n, int season) => EpisodeInfo(
      id: id,
      title: title,
      episodeNumber: n,
      seasonNumber: season,
    );

/// Two seasons of one series, each with its own episode titles.
Map<String, BrowseResponse> twoSeasonSeries() => {
      'series-1': BrowseResponse(items: [
        CatalogItem(id: 's1', isDir: true, title: 'Stagione 1'),
        CatalogItem(id: 's2', isDir: true, title: 'Stagione 2'),
      ]),
      's1': BrowseResponse(
          episodes: [_ep('a-1', 'Uno', 1, 1), _ep('a-2', 'Due', 2, 1)]),
      's2': BrowseResponse(
          episodes: [_ep('b-1', 'Tre', 1, 2), _ep('b-2', 'Quattro', 2, 2)]),
    };

Future<MediaRepository> start(Map<String, BrowseResponse> byParent) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  getIt.registerSingleton<MediaGrpcClient>(_FakeClient(byParent));
  return MediaRepository(prefs, AuthInterceptor());
}

Future<List<PlaybackEpisode>?> resolve(MediaRepository repo, String target) =>
    resolvePlaybackEpisodes(repo,
        pluginId: 'p', parentId: 'series-1', target: episodeMatchKey(target));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    clearPlaybackEpisodeCache();
    await getIt.reset();
  });

  test('a resume from another season gets that season, not the cached one',
      () async {
    final repo = await start(twoSeasonSeries());
    final client = getIt<MediaGrpcClient>() as _FakeClient;

    // 1. Resume season 2: the walk lands on 's2' and it is cached under the
    // series key.
    final s2 = await resolve(repo, 'Quattro');
    expect(s2!.map((e) => e.id), ['b-1', 'b-2']);

    // 2. Resume season 1 of the same series in the same session.
    final s1 = await resolve(repo, 'Uno');
    expect(s1!.map((e) => e.id), ['a-1', 'a-2']);
    // The second resume re-walks and stops at season 1 (the first resume's
    // walk already passed through 's1' looking for the season-2 title). The
    // walk needs no new RPC: the repository's browse cache holds 'series-1',
    // 's1' and 's2' from the first one, and each directory answers for itself.
    expect(client.browsed, ['series-1', 's1', 's2']);

    // 3. The list the player was handed actually holds the playing episode —
    // otherwise _applyResolvedEpisodes returns early and prev/next never
    // appears. currentId is the resolved stream id, not the bare episode id.
    expect(
        matchPlaybackEpisode(s1,
            currentId: 'stream-abc', target: episodeMatchKey('Uno')),
        greaterThanOrEqualTo(0));
  });

  test('going back to the first season never serves the other season\'s list',
      () async {
    final repo = await start(twoSeasonSeries());

    final first = await resolve(repo, 'Quattro');
    final middle = await resolve(repo, 'Uno');
    final back = await resolve(repo, 'Quattro');
    expect(first!.map((e) => e.id), ['b-1', 'b-2']);
    expect(middle!.map((e) => e.id), ['a-1', 'a-2']);
    expect(back!.map((e) => e.id), ['b-1', 'b-2']);
    // Every one of the three resumes lands the player on its own episode.
    expect(
        matchPlaybackEpisode(first,
            currentId: 'stream-1', target: episodeMatchKey('Quattro')),
        greaterThanOrEqualTo(0));
    expect(
        matchPlaybackEpisode(middle,
            currentId: 'stream-2', target: episodeMatchKey('Uno')),
        greaterThanOrEqualTo(0));
    expect(
        matchPlaybackEpisode(back,
            currentId: 'stream-3', target: episodeMatchKey('Quattro')),
        greaterThanOrEqualTo(0));
  });

  test('the same season still comes from the cache, with no extra browse',
      () async {
    final repo = await start(twoSeasonSeries());
    final client = getIt<MediaGrpcClient>() as _FakeClient;

    final first = await resolve(repo, 'Due');
    final asked = [...client.browsed];
    expect(asked, ['series-1', 's1']);
    final again = await resolve(repo, 'Due');
    expect(again!.map((e) => e.id), first!.map((e) => e.id));
    expect(client.browsed, asked);
  });

  test('a flat parent is unaffected even when the title is unknown', () async {
    final repo = await start({
      'series-1': BrowseResponse(episodes: [
        _ep('f-1', 'Uno', 1, 1),
        _ep('f-2', 'Due', 2, 1),
      ]),
    });
    final client = getIt<MediaGrpcClient>() as _FakeClient;

    final eps = await resolve(repo, 'Sconosciuto');
    expect(eps!.map((e) => e.id), ['f-1', 'f-2']);
    expect(client.browsed, ['series-1']);
  });
}
