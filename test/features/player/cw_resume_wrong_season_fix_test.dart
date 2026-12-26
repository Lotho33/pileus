// Resuming "Continua a vedere" of season 2 on a series whose plugin titles
// every season's episodes the same way ("Episodio 3" in season 1 too).
//
// The CW tap carries the episode and its parent but no episode list, so the
// player rebuilds one by walking the series' season directories until one
// holds the playing title (playback_episode_list.dart). When the plugin names
// the episodes «Episodio N» in *every* season — the shape this repo's own
// fixtures use — the walk stops at the first directory, so a season-2 resume
// adopts season 1's list: the badge reads S01E03, «Prossimo episodio» is
// S01E04, and the 90% roll-forward writes that episode to Continue Watching
// and deletes the row that was being resumed — the real viewing point of
// S02E03 is lost.
//
// The row already carries the season (ContinueWatchingItem.seasonNumber, sent
// by continue_watching_launch.dart), and a directory tagged with another
// season can never hold that episode, whatever its titles say.
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/continue_watching_launch.dart';
import 'package:pileus/features/player/cw_progress.dart';
import 'package:pileus/features/player/episode_nav.dart';
import 'package:pileus/features/player/models/playback_args.dart';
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

/// What the player's Continue Watching bookkeeping writes, recorded.
class _Writer extends MediaRepository {
  _Writer(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  final List<String> persisted = [];
  final List<int> persistedSeasons = [];
  final List<int> persistedEpisodes = [];
  final List<String> deletes = [];

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: const []);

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
    persisted.add(mediaId);
    persistedSeasons.add(seasonNumber);
    persistedEpisodes.add(episodeNumber);
    return ProgressResponse();
  }

  @override
  Future<bool> deleteProgress({
    required String providerID,
    required String playableID,
    bool queueOffline = true,
  }) async {
    deletes.add(playableID);
    return true;
  }
}

EpisodeInfo _ep(String id, String title, int n, int season) => EpisodeInfo(
      id: id,
      title: title,
      episodeNumber: n,
      seasonNumber: season,
    );

/// Two seasons whose episodes are titled the same in both — «Episodio 3» is
/// in each of them.
Map<String, BrowseResponse> twoSeasonSeries() => {
      'series-1': BrowseResponse(items: [
        CatalogItem(id: 'dir-1', isDir: true, title: 'Stagione 1'),
        CatalogItem(id: 'dir-2', isDir: true, title: 'Stagione 2'),
      ]),
      'dir-1': BrowseResponse(episodes: [
        for (var n = 1; n <= 8; n++) _ep('s1-e$n', 'Episodio $n', n, 1),
      ]),
      'dir-2': BrowseResponse(episodes: [
        for (var n = 1; n <= 4; n++) _ep('s2-e$n', 'Episodio $n', n, 2),
      ]),
    };

/// A CW row for «Episodio 3» of [season]: playableID is the stream id of the
/// source that was playing, not the bare episode id.
ContinueWatchingItem _rowOfSeason(int season) => ContinueWatchingItem(
      providerID: 'p',
      playableID: 'stream-s$season-e3',
      parentID: 'series-1',
      title: 'Episodio 3',
      poster: '',
      progressTime: 1200,
      totalTime: 2700,
      showTitle: 'La serie',
      seasonNumber: season,
      episodeNumber: 3,
    );

const _row = ContinueWatchingItem(
  providerID: 'p',
  playableID: 'stream-s2-e3',
  parentID: 'series-1',
  title: 'Episodio 3',
  poster: '',
  progressTime: 1200,
  totalTime: 2700,
  showTitle: 'La serie',
  seasonNumber: 2,
  episodeNumber: 3,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MediaRepository repo;
  late _FakeClient client;
  late _Writer writer;

  Future<void> start() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient(twoSeasonSeries());
    getIt.registerSingleton<MediaGrpcClient>(client);
    repo = MediaRepository(prefs, AuthInterceptor());
    writer = _Writer(prefs);
  }

  tearDown(() async {
    clearPlaybackEpisodeCache();
    await getIt.reset();
  });

  PlaybackArgs resumeArgs(ContinueWatchingItem item) =>
      PlaybackArgs.fromExtra(continueWatchingPlayerExtra(item),
          pluginId: 'p', mediaId: item.playableID);

  Future<List<PlaybackEpisode>?> resolve(PlaybackArgs args) =>
      resolvePlaybackEpisodes(repo,
          pluginId: 'p',
          parentId: 'series-1',
          target: episodeMatchKey(args.title ?? ''),
          seasonNumber: args.seasonNumber);

  test('the CW tap carries no list but does carry the season', () {
    final args = resumeArgs(_row);
    expect(args.episodeList, isEmpty);
    expect(args.seasonNumber, 2);
  });

  test('a season-2 resume with repeated titles adopts season 2', () async {
    await start();
    final eps = await resolve(resumeArgs(_row));
    expect(eps!.map((e) => e.id), ['s2-e1', 's2-e2', 's2-e3', 's2-e4']);
    expect(client.browsed, contains('dir-2'));
  });

  test('the adopted list puts the badge and «next» on season 2', () async {
    await start();
    final args = resumeArgs(_row);
    final eps = await resolve(args);
    final nav = EpisodeNavState.fromArgs(args);
    expect(
        nav.adoptResolved(eps!,
            currentId: _row.playableID,
            target: episodeMatchKey(args.title ?? '')),
        isTrue);
    expect(nav.episodeList, ['s2-e1', 's2-e2', 's2-e3', 's2-e4']);
    expect(nav.currentSeasonNumber, 2);
    expect(nav.currentEpisodeNumber, 3);
    expect(nav.episodeList[nav.episodeIndex + 1], 's2-e4');
  });

  test('a season-1 list cached earlier is not served to a season-2 resume',
      () async {
    await start();
    final first = await resolve(resumeArgs(_rowOfSeason(1)));
    expect(first!.first.id, 's1-e1');
    final second = await resolve(resumeArgs(_row));
    expect(second!.map((e) => e.id), ['s2-e1', 's2-e2', 's2-e3', 's2-e4']);
  });

  test('the 90% roll-forward writes S02E04, not a season-1 episode', () async {
    await start();
    final args = resumeArgs(_row);
    final eps = await resolve(args);
    final nav = EpisodeNavState.fromArgs(args);
    expect(
        nav.adoptResolved(eps!,
            currentId: _row.playableID,
            target: episodeMatchKey(args.title ?? '')),
        isTrue);
    final snap = CwSnapshot(
      pluginId: 'p',
      cwId: _row.playableID,
      parentId: 'series-1',
      title: args.title ?? '',
      showTitle: 'La serie',
      episodeList: nav.episodeList,
      episodeIndex: nav.episodeIndex,
      episodeTitles: nav.episodeTitles,
      episodeThumbs: nav.episodeThumbs,
      seasonNumbers: nav.seasonNumbers,
      episodeNumbers: nav.episodeNumbers,
    );
    expect(snap.seasonNumber, 2);
    expect(snap.episodeNumber, 3);
    final t = ContinueWatchingTracker(
        snapshot: () => snap, isLive: false, repo: writer);
    await t.maybeClear(
        position: const Duration(seconds: 92),
        duration: const Duration(seconds: 100));
    expect(writer.persisted, ['s2-e4']);
    expect(writer.persistedSeasons, [2]);
    expect(writer.persistedEpisodes, [4]);
    // The finished row is closed only after the right one was written.
    expect(writer.deletes, [_row.playableID]);
  });

  test('a row with no season number keeps the title-only walk', () async {
    await start();
    final eps = await resolve(resumeArgs(const ContinueWatchingItem(
      providerID: 'p',
      playableID: 'stream-s1-e3',
      parentID: 'series-1',
      title: 'Episodio 3',
      poster: '',
      progressTime: 1200,
      totalTime: 2700,
    )));
    // Nothing knows the season, so the old behaviour is all there is to go on.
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
  });
}
