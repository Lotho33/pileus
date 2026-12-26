// Resuming from "Continua a vedere" left the MOBILE player stuck on one
// season: no "Prossimo episodio", no next/previous buttons, auto-advance dead.
//
// The CW route extra (continue_watching_launch.dart) carries the episode and
// its parent but no `allSeasonIds`, so PlaybackArgs.allSeasonIds stays `const
// []` for the whole session. mobile_playback_screen.dart read both its
// prev/next gates and its season crossing straight off widget.args, and its
// episode-list backfill (_resolveEpisodeListIfMissing → _applyResolvedEpisodes)
// rebuilt only the episode list — never the sibling season list the TV player
// backfills (presentation/playback_screen/view.dart's _resolveSeasonsIfMissing).
// Past the last episode of the resumed season:
//   _hasNextEpisode → false (the gate's season half is `isNotEmpty`-guarded),
//   _goToNextEpisode → returns at the same gate,
//   a crossing requested anyway → stepToAdjacentSeason(allSeasonIds: []) →
//   null, with no browse even attempted (episode_nav.dart) → silent dead end.
//
// The fix: the mobile player keeps the season list in state, backfills it from
// the series' own GetDetails (seasonsOfDetails) once it has rebuilt its episode
// list, and gates/steps with that.
//
// No widget test here on purpose: the screen builds its engine with the
// PlayerEngine.create() factory, which is not injectable (see
// test/features/player/episode_prefetch_dispose_fix_test.dart). So the gates
// and the crossing's *argument* are guarded on the real source, while the
// episode rebuild, the season lookup and the crossing itself run the real
// production code.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/continue_watching_launch.dart';
import 'package:pileus/features/player/episode_nav.dart';
import 'package:pileus/features/player/episode_poster.dart'
    show numberForEpisode;
import 'package:pileus/features/player/models/playback_args.dart';
import 'package:pileus/features/player/playback_episode_cache.dart';
import 'package:pileus/features/player/playback_episode_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

const kMobileScreen = 'lib/mobile/mobile_playback_screen.dart';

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

/// The body of the first [marker] in [src], braces balanced.
String? _body(String src, String marker) {
  final from = src.indexOf(marker);
  if (from < 0) return null;
  var depth = 0;
  for (var i = from; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) return src.substring(from, i + 1);
  }
  return null;
}

/// An expression-bodied member (`bool get x => ...;`): from [marker] to its
/// terminating `;` — there is no brace to match.
String? _statement(String src, String marker) {
  final from = src.indexOf(marker);
  if (from < 0) return null;
  final end = src.indexOf(';', from);
  if (end < 0) return null;
  return src.substring(from, end + 1);
}

/// Transcription of mobile_playback_screen.dart's `_hasNextEpisode` (line
/// ~784): past the last entry of the episode list, a season crossing only
/// counts when the season list is known. [gateUsesState] is read off the real
/// source — false before the fix, where the season half reads
/// widget.args.allSeasonIds (empty on every resume).
bool mobileHasNextEpisode({
  required int episodeIndex,
  required int episodeListLength,
  required List<String> launchSeasonIds,
  required List<String> stateSeasonIds,
  required int seasonIndex,
  required bool gateUsesState,
}) {
  final seasonIds = gateUsesState ? stateSeasonIds : launchSeasonIds;
  return episodeIndex < episodeListLength - 1 ||
      (seasonIndex < seasonIds.length - 1 && seasonIds.isNotEmpty);
}

Future<MediaRepository> start() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  getIt.registerSingleton<MediaGrpcClient>(
      _FakeClient(_twoSeasonSeries(), _seriesDetails()));
  return MediaRepository(prefs, AuthInterceptor());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MediaRepository repo;
  late _FakeClient client;

  setUp(() async {
    repo = await start();
    client = getIt<MediaGrpcClient>() as _FakeClient;
  });

  tearDown(() async {
    clearPlaybackEpisodeCache();
    await getIt.reset();
  });

  /// What a Continue Watching tap actually delivers to the player.
  Future<PlaybackArgs> resumeArgs() async {
    final args = PlaybackArgs.fromExtra(continueWatchingPlayerExtra(_cwItem()),
        pluginId: 'p', mediaId: 's1-e8');
    expect(args.allSeasonIds, isEmpty);
    expect(args.episodeList, isEmpty);
    return args;
  }

  /// The mobile rebuild: the episode list of the season it finds, and the
  /// index the playing episode lands on.
  Future<List<PlaybackEpisode>> resumedEpisodes() async {
    final args = await resumeArgs();
    final eps = await resolvePlaybackEpisodes(repo,
        pluginId: args.epPluginId,
        parentId: args.parentId,
        target: episodeMatchKey(_resumedTitle));
    expect(eps, isNotNull);
    return eps!;
  }

  test('the episode rebuild never looks past its own season', () async {
    await resumedEpisodes();
    // Season 2 is not touched: before the fix nothing in the session knows
    // it exists, so there is no "next" once s1-e8 ends.
    expect(client.browsed, ['series-1', 'dir-1']);
  });

  test('at the last episode of season 1 the crossing finds nothing', () async {
    final args = await resumeArgs();
    final eps = await resumedEpisodes();
    final idx = matchPlaybackEpisode(eps,
        currentId: 's1-e8', target: episodeMatchKey(_resumedTitle));

    // The gate the banner, the buttons and auto-advance all read: no "next".
    expect(
        mobileHasNextEpisode(
            episodeIndex: idx,
            episodeListLength: eps.length,
            launchSeasonIds: args.allSeasonIds,
            stateSeasonIds: args.allSeasonIds,
            seasonIndex: args.seasonIndex,
            gateUsesState: true),
        isFalse,
        reason: 'sanity: with no season list at all there is nothing next');

    // And the crossing auto-advance/the next button would request lands
    // nowhere — episode_nav short-circuits before a single browse.
    final browsesBefore = client.browsed.length;
    expect(
        await stepToAdjacentSeason(repo,
            pluginId: 'p',
            allSeasonIds: args.allSeasonIds,
            seasonIndex: args.seasonIndex,
            forward: true),
        isNull);
    expect(client.browsed.length, browsesBefore,
        reason: 'an empty season list must not even try the network');
  });

  test(
      'the mobile player gates "next" on the season list it backfills, and '
      'the crossing reaches season 2', () async {
    final src = File(kMobileScreen).readAsStringSync();
    final gate = _statement(src, 'bool get _hasNextEpisode =>');
    expect(gate, isNotNull, reason: '$kMobileScreen: no _hasNextEpisode');
    final gateUsesState = gate!.contains('_curSeasonIds') &&
        !gate.contains('widget.args.allSeasonIds');

    final args = await resumeArgs();
    final eps = await resumedEpisodes();
    final idx = matchPlaybackEpisode(eps,
        currentId: 's1-e8', target: episodeMatchKey(_resumedTitle));

    // The backfill the fix adds, run exactly as the screen runs it: the
    // series' GetDetails, positioned by the playing episode's own season.
    final details = await repo.getDetails(args.epPluginId, args.parentId);
    final seasons = seasonsOfDetails(details,
        currentSeasonNumber:
            numberForEpisode([for (final e in eps) e.seasonNumber], idx));
    expect(seasons, isNotNull);
    expect(seasons!.ids, ['dir-1', 'dir-2']);
    expect(seasons.seasonIndex, 0);

    expect(
        mobileHasNextEpisode(
            episodeIndex: idx,
            episodeListLength: eps.length,
            launchSeasonIds: args.allSeasonIds,
            stateSeasonIds: seasons.ids,
            seasonIndex: seasons.seasonIndex,
            gateUsesState: gateUsesState),
        isTrue,
        reason: 'resuming on the last episode of season 1 must still offer '
            '"Prossimo episodio" (banner + buttons + auto-advance), otherwise '
            'the series stops dead and the user has to leave the player');

    final step = await stepToAdjacentSeason(repo,
        pluginId: 'p',
        allSeasonIds: seasons.ids,
        seasonIndex: seasons.seasonIndex,
        forward: true);
    expect(step!.seasonIndex, 1);
    expect(step.episodes.ids, ['s2-e1', 's2-e2']);
    expect(step.episodeIndex, 0);
  });

  test('a resume from the second season does not jump back to the first',
      () async {
    final details = await repo.getDetails('p', 'series-1');
    final seasons = seasonsOfDetails(details, currentSeasonNumber: 2);
    expect(seasons!.seasonIndex, 1);
    expect(
        await stepToAdjacentSeason(repo,
            pluginId: 'p',
            allSeasonIds: seasons.ids,
            seasonIndex: seasons.seasonIndex,
            forward: true),
        isNull);
  });

  // The rest of the fix is State-only code no test can mount: each check
  // below is a line the player has to carry.
  test('mobile backfills the season list after the episode list', () {
    final src = File(kMobileScreen).readAsStringSync();

    final list =
        _body(src, 'Future<void> _resolveEpisodeListIfMissing() async {');
    expect(list, isNotNull,
        reason: '$kMobileScreen: no _resolveEpisodeListIfMissing');
    final apply = list!.indexOf('_applyResolvedEpisodes(eps, target)');
    final seasons = list.indexOf('_resolveSeasonsIfMissing()');
    expect(apply, greaterThan(-1));
    expect(seasons, greaterThan(apply),
        reason: '$kMobileScreen: the season list must be looked up after the '
            'episode list — the playing season is read off the episode it '
            'landed on');

    final fill = _body(src, 'Future<void> _resolveSeasonsIfMissing() async {');
    expect(fill, isNotNull,
        reason: '$kMobileScreen: no _resolveSeasonsIfMissing — a Continue '
            'Watching resume carries no allSeasonIds, so without this lookup '
            'the player has no way past the last episode of its season');
    expect(fill, contains('seasonsOfDetails'));
    expect(fill, contains('_curSeasonIds = seasons.ids'));
    expect(fill, contains('_curSeasonIndex = seasons.seasonIndex'));
    // One-shot: a launch that already carried the seasons keeps them, so the
    // backfill is only ever the resume path's lookup.
    expect(fill, contains('_curSeasonIds.isNotEmpty'));
  });

  test('the mobile crossing and the next route use the tracked seasons', () {
    final src = File(kMobileScreen).readAsStringSync();

    final crossing = _body(src, 'Future<void> _resolveEpisodeAt(');
    expect(crossing, isNotNull);
    expect(crossing, contains('allSeasonIds: _curSeasonIds'),
        reason: '$kMobileScreen: _resolveEpisodeAt must step with the '
            'backfilled season list, not widget.args.allSeasonIds (empty on '
            'a resume → stepToAdjacentSeason returns null)');

    final prev = _statement(src, 'bool get _hasPreviousEpisode =>');
    expect(prev, isNotNull);
    expect(prev, isNot(contains('widget.args.allSeasonIds')));

    // The route pushed when the crossing cold-resolves an episode in the
    // next season: it has to carry the seasons the session learned, or the
    // screen it lands on is stuck again.
    expect(src, contains("'allSeasonIds': _curSeasonIds"),
        reason: '$kMobileScreen: the pushed route extra must carry the '
            'tracked season ids');
    expect(src, contains("'allSeasonLabels': _curSeasonLabels"));
  });

  test('a normal series launch still seeds the seasons from the extra', () {
    final init =
        _body(File(kMobileScreen).readAsStringSync(), 'void initState() {');
    expect(init, isNotNull);
    expect(init, contains('_curSeasonIds = widget.args.allSeasonIds'));
    expect(init, contains('_curSeasonLabels = widget.args.allSeasonLabels'));
  });
}
