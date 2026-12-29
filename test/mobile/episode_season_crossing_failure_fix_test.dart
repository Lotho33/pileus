// A transient network failure while crossing a season boundary left the
// MOBILE player's episode navigation dead for the rest of the session.
//
// _resolveEpisodeAt's season-boundary branch commits the ADJACENT season's
// episode list and season index (_curEpisodeList/_curSeasonIndex, and their
// parallel title/thumb/number lists) and only then recurses to resolve the
// target episode. That recursion's cold path awaits getStreams (20s timeout,
// or any RPC error) with no try/catch of its own, so the throw lands in
// _goToNextEpisode/_goToPreviousEpisode's catch — which clears
// _resolvingEpisode and shows «Impossibile cambiare episodio: …» but never
// touches the state the branch already committed. _curEpisodeIndex stays the
// episode still playing (7 of season 1's 8) against season 2's 2-episode
// list, so from that moment on, for the whole session:
//   _hasNextEpisode     → 7 < 2-1 false, 1 < 2-1 false → «Prossimo episodio»
//                         gone (banner, buttons, auto-advance);
//   _hasPreviousEpisode → 7 > 0 true → «Precedente» still up, but every tap
//                         resolves index 6 against the 2-long list → boundary
//                         → forward from the LAST season → stepToAdjacentSeason
//                         returns null → that branch only clears the flag and
//                         returns: the button does nothing, silently;
// and neither list is ever rebuilt again — the backfills are one-shot, guarded
// on their list already being non-empty and only called from initState. The
// user has to leave the player and come back.
//
// The fix: a crossing that fails to resolve its target episode puts the season
// it committed back (and rethrows, so the callers still show the error).
//
// No widget test on purpose, same reason as
// test/mobile/mobile_cw_resume_season_crossing_fix_test.dart: the screen
// builds its engine with the PlayerEngine.create() factory, which is not
// injectable, and every next/previous entry point is gated on _started, which
// only a real decode flips. So the crossing itself runs the real production
// code, the commit/rollback ordering is read off the real source, and the two
// gates are transcribed from it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        BrowseRequest,
        BrowseResponse,
        DetailsRequest,
        DetailsResponse,
        EpisodeInfo,
        MediaGrpcClient;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/episode_nav.dart'
    show stepToAdjacentSeason;
import 'package:shared_preferences/shared_preferences.dart';

const kMobileScreen = 'lib/mobile/mobile_playback_screen.dart';

class _FakeClient implements MediaGrpcClient {
  final Map<String, BrowseResponse> byParent;
  _FakeClient(this.byParent);

  @override
  Future<BrowseResponse> browse(BrowseRequest request) async =>
      byParent[request.parentId] ?? BrowseResponse();

  @override
  Future<DetailsResponse> getDetails(DetailsRequest request,
          {bool urgent = false}) async =>
      DetailsResponse();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

EpisodeInfo _ep(String id, String title, int n, int season) => EpisodeInfo(
      id: id,
      title: title,
      episodeNumber: n,
      seasonNumber: season,
    );

const _seasonIds = ['dir-1', 'dir-2'];

/// Season 1's eight episodes — what a normal series launch hands the player.
final _season1Ids = [for (var n = 1; n <= 8; n++) 's1-e$n'];

Map<String, BrowseResponse> _twoSeasonSeries() => {
      'dir-1': BrowseResponse(episodes: [
        for (var n = 1; n <= 8; n++) _ep('s1-e$n', 'Episodio $n', n, 1),
      ]),
      // The season a crossing lands on: two episodes, not eight.
      'dir-2': BrowseResponse(episodes: [
        _ep('s2-e1', 'Episodio 1', 1, 2),
        _ep('s2-e2', 'Episodio 2', 2, 2),
      ]),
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

/// An expression-bodied member (`bool get x => …;`): from [marker] to its
/// terminating `;` — there is no brace to match.
String? _statement(String src, String marker) {
  final from = src.indexOf(marker);
  if (from < 0) return null;
  final end = src.indexOf(';', from);
  if (end < 0) return null;
  return src.substring(from, end + 1);
}

/// What the season-boundary branch of `_resolveEpisodeAt` does: it commits the
/// adjacent season, resolves the target episode, and — since the fix — puts
/// the committed season back when that resolve throws. [rollsBack] is read off
/// the real source (see [_crossingRollsBack]), so this replays what the screen
/// actually does rather than an idealised one.
class _Session {
  _Session({
    required this.episodeIndex,
    required this.episodeList,
    required this.seasonIndex,
  });

  final int episodeIndex;
  final List<String> episodeList;
  final int seasonIndex;

  /// The crossing forward, with [resolveSucceeded] standing in for the cold
  /// path's getStreams answering (false = the 20s timeout / RPC error the
  /// report describes).
  _Session crossedTo(
    List<String> adjacentList,
    int adjacentSeasonIndex, {
    required bool resolveSucceeded,
    required bool rollsBack,
  }) {
    final committed = _Session(
      // _curEpisodeIndex/_curMediaId are only written once the resolve
      // succeeds, so a failed crossing leaves the episode playing alone.
      episodeIndex: episodeIndex,
      episodeList: adjacentList,
      seasonIndex: adjacentSeasonIndex,
    );
    if (resolveSucceeded) return committed;
    return rollsBack
        ? _Session(
            episodeIndex: episodeIndex,
            episodeList: episodeList,
            seasonIndex: seasonIndex)
        : committed;
  }
}

/// Transcription of mobile_playback_screen.dart's two gates (line ~792): the
/// index is read against the episode list the session holds, past its end a
/// season crossing counts only when the season list is known. The expressions
/// are checked against the real source in
/// 'the gates still read the state the crossing commits'.
bool mobileHasNextEpisode({
  required int episodeIndex,
  required int episodeListLength,
  required int seasonIndex,
  required List<String> seasonIds,
}) =>
    episodeIndex < episodeListLength - 1 ||
    (seasonIndex < seasonIds.length - 1 && seasonIds.isNotEmpty);

bool mobileHasPreviousEpisode({
  required int episodeIndex,
  required int episodeListLength,
  required int seasonIndex,
  required List<String> seasonIds,
}) =>
    episodeIndex > 0 || (seasonIndex > 0 && seasonIds.isNotEmpty);

/// Whether the boundary branch of `_resolveEpisodeAt` restores the season it
/// committed when the recursive resolve throws.
bool _crossingRollsBack(String src) {
  final crossing = _body(src, 'Future<void> _resolveEpisodeAt(');
  if (crossing == null) return false;
  final branch =
      _body(crossing, 'if (newIndex < 0 || newIndex >= episodeList.length) {');
  if (branch == null) return false;
  final commit = branch.indexOf('_curSeasonIndex = newSeasonIndex;');
  final catchAt = branch.indexOf('} catch');
  if (commit < 0 || catchAt < 0) return false;
  final handler = branch.substring(catchAt);
  return handler.contains('_curEpisodeList = ') &&
      handler.contains('_curSeasonIndex = ') &&
      handler.contains('rethrow');
}

Future<MediaRepository> start() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  getIt.registerSingleton<MediaGrpcClient>(_FakeClient(_twoSeasonSeries()));
  return MediaRepository(prefs, AuthInterceptor());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MediaRepository repo;

  setUp(() async {
    repo = await start();
  });

  tearDown(() async => getIt.reset());

  test(
      'a crossing that fails to resolve its episode puts the committed '
      'season back and still shows the error', () {
    final src = File(kMobileScreen).readAsStringSync();
    final crossing = _body(src, 'Future<void> _resolveEpisodeAt(');
    expect(crossing, isNotNull, reason: '$kMobileScreen: no _resolveEpisodeAt');
    final branch = _body(
        crossing!, 'if (newIndex < 0 || newIndex >= episodeList.length) {');
    expect(branch, isNotNull,
        reason: '$kMobileScreen: no season-boundary branch in '
            '_resolveEpisodeAt');

    final commit = branch!.indexOf('_curSeasonIndex = newSeasonIndex;');
    final recursion = branch.indexOf('await _resolveEpisodeAt(targetIndex,');
    expect(commit, greaterThan(-1));
    expect(recursion, greaterThan(commit),
        reason: 'sanity: the branch commits the adjacent season and only '
            'then resolves the episode it landed on');

    expect(branch.indexOf('try {'), greaterThan(commit),
        reason: '$kMobileScreen: the recursion must be caught — its cold path '
            'awaits getStreams (20s timeout) and getStreams errors, and the '
            'throw would otherwise land in _goToNextEpisode/_goToPrevious'
            'Episode\'s catch, which only clears _resolvingEpisode');
    expect(_crossingRollsBack(src), isTrue,
        reason: '$kMobileScreen: a failed crossing must restore '
            '_curEpisodeList/_curSeasonIndex — leaving the playing episode\'s '
            'index against the adjacent season\'s list kills both gates for '
            'the rest of the session, and no backfill runs again');

    // The callers still have to surface the failure: without the rethrow the
    // user gets a button that does nothing instead of an error.
    final handler = branch.substring(branch.indexOf('} catch'));
    expect(handler, contains('rethrow'));
  });

  test(
      'after the failure both directions still navigate, while the stranded '
      'state does not', () async {
    final src = File(kMobileScreen).readAsStringSync();
    final rollsBack = _crossingRollsBack(src);

    // Last episode of season 1, as a normal launch seeds it.
    final playing =
        _Session(episodeIndex: 7, episodeList: _season1Ids, seasonIndex: 0);
    expect(
        mobileHasNextEpisode(
            episodeIndex: playing.episodeIndex,
            episodeListLength: playing.episodeList.length,
            seasonIndex: playing.seasonIndex,
            seasonIds: _seasonIds),
        isTrue,
        reason: 'sanity: the crossing is reachable from the last episode');

    // The real crossing: season 2 holds two episodes, landed on its first.
    final step = await stepToAdjacentSeason(repo,
        pluginId: 'p', allSeasonIds: _seasonIds, seasonIndex: 0, forward: true);
    expect(step!.episodes.ids, ['s2-e1', 's2-e2']);
    expect(step.episodeIndex, 0);

    // What a stranded session looks like — the symptom, kept here so the
    // fix's effect is measurable against it.
    final stranded = playing.crossedTo(step.episodes.ids, step.seasonIndex,
        resolveSucceeded: false, rollsBack: false);
    expect(
        mobileHasNextEpisode(
            episodeIndex: stranded.episodeIndex,
            episodeListLength: stranded.episodeList.length,
            seasonIndex: stranded.seasonIndex,
            seasonIds: _seasonIds),
        isFalse,
        reason: 'sanity: index 7 against a 2-episode list at the last season '
            'has no next');
    expect(
        mobileHasPreviousEpisode(
            episodeIndex: stranded.episodeIndex,
            episodeListLength: stranded.episodeList.length,
            seasonIndex: stranded.seasonIndex,
            seasonIds: _seasonIds),
        isTrue,
        reason: 'sanity: «Precedente» stays visible on a stranded session');

    // What the screen actually leaves behind after the same failure.
    final after = playing.crossedTo(step.episodes.ids, step.seasonIndex,
        resolveSucceeded: false, rollsBack: rollsBack);
    expect(after.episodeList, _season1Ids,
        reason: 'the episode list must still describe the episode playing');
    expect(after.seasonIndex, 0);
    expect(
        mobileHasNextEpisode(
            episodeIndex: after.episodeIndex,
            episodeListLength: after.episodeList.length,
            seasonIndex: after.seasonIndex,
            seasonIds: _seasonIds),
        isTrue,
        reason: '«Prossimo episodio» must survive a failed crossing, '
            'otherwise the series stops dead until the player is restarted');
    expect(
        mobileHasPreviousEpisode(
            episodeIndex: after.episodeIndex,
            episodeListLength: after.episodeList.length,
            seasonIndex: after.seasonIndex,
            seasonIds: _seasonIds),
        isTrue);
  });

  test('on the stranded state a «Precedente» tap goes nowhere, and says so',
      () async {
    // Index 6 against season 2's two-episode list is a boundary step, and
    // forward from the LAST season has nowhere to step to.
    expect(
        await stepToAdjacentSeason(repo,
            pluginId: 'p',
            allSeasonIds: _seasonIds,
            seasonIndex: 1,
            forward: true),
        isNull);

    final src = File(kMobileScreen).readAsStringSync();
    final crossing = _body(src, 'Future<void> _resolveEpisodeAt(');
    final branch = _body(
        crossing!, 'if (newIndex < 0 || newIndex >= episodeList.length) {');
    final nullBranch = _body(branch!, 'if (step == null) {');
    expect(nullBranch, isNotNull);
    // The tap still goes nowhere — no episode is opened — but it is not
    // silent any more: the branch clears _resolvingEpisode and says so, the
    // way the TV player does (see
    // test/features/player/next_episode_empty_season_fix_test.dart).
    expect(nullBranch, contains('_playbackError'));
  });

  test('the gates still read the state the crossing commits', () {
    final src = File(kMobileScreen).readAsStringSync();
    final next = _statement(src, 'bool get _hasNextEpisode =>');
    expect(next, isNotNull);
    expect(next, contains('_curEpisodeIndex < _curEpisodeList.length - 1'));
    expect(next, contains('_curSeasonIndex < _curSeasonIds.length - 1'));
    final prev = _statement(src, 'bool get _hasPreviousEpisode =>');
    expect(prev, isNotNull);
    expect(prev, contains('_curEpisodeIndex > 0'));
  });

  test('nothing rebuilds the lists again inside the session', () {
    final src = File(kMobileScreen).readAsStringSync();
    final init = _body(src, 'void initState() {');
    expect(init, isNotNull);
    expect(init, contains('_resolveEpisodeListIfMissing()'),
        reason: 'the episode-list backfill is the launch path\'s, once');
    // Both guards bail out as soon as their list is non-empty, so a stranded
    // session (or a rolled-back one, whose season-1 list is intact) never
    // gets a second look at the series.
    expect(_body(src, 'Future<void> _resolveEpisodeListIfMissing() async {'),
        contains('_curEpisodeList.isNotEmpty'));
    expect(_body(src, 'Future<void> _resolveSeasonsIfMissing() async {'),
        contains('_curSeasonIds.isNotEmpty'));
  });
}
