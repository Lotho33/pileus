// «Prossimo episodio» on a series whose next season directory holds no
// episodes (specials, a season the plugin never filled) did nothing at all on
// desktop, mobile and web — and said nothing.
//
// EpisodeNavState.hasNext is optimistic on purpose: its season half only knows
// the season *list*, so the last episode of season 1 of a two-season series
// proposes the crossing before anything browses season 2. When that browse
// comes back with no episodes, loadSeasonEpisodes returns null and
// stepToAdjacentSeason → resolveNext returns null too — but nothing was
// committed, so hasNext stayed true and the button/banner kept being proposed.
// The three non-TV consumers then returned quietly: desktop's and web's
// _goToNextEpisode cleared _resolvingEpisode on a null target, and mobile's
// _resolveEpisodeAt did the same on a null step. The TV player,
// presentation/playback_screen/view.dart, shows «Fine della serie: nessun
// episodio successivo» instead — so the same state read differently per
// platform, and on desktop/mobile/web the countdown reached zero with the
// video simply stopping.
//
// The fix, in the shape the TV player already has:
//   * a forward crossing that deterministically finds nothing marks the state
//     exhausted, so hasNext goes false and the button/banner stop being
//     proposed;
//   * the three consumers show the TV's message instead of returning.
//
// The screens cannot be mounted in a widget test (same reason as
// test/mobile/episode_season_crossing_failure_fix_test.dart: the engine comes
// from the non-injectable PlayerEngine.create() factory, and every next/
// previous entry point is gated on a started video), so the nav state runs the
// real production code and the three consumers' branches are read off the real
// source.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show BrowseResponse, EpisodeInfo;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/episode_nav.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The message the TV player shows for this state — the one the three screens
/// have to show too.
const kEndOfSeries = 'Fine della serie: nessun episodio successivo';

const kDesktopScreen = 'lib/desktop/desktop_playback_screen.dart';
const kMobileScreen = 'lib/mobile/mobile_playback_screen.dart';
const kWebScreen = 'lib/web/web_playback_screen.dart';
const kTvScreen = 'lib/features/player/presentation/playback_screen/view.dart';

/// Crossing a season boundary — the same fake the existing episode_nav_test
/// uses: browse() answers per directory id, and nothing else is touched.
class _Repo extends MediaRepository {
  _Repo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  final Map<String, BrowseResponse> seasons = {};
  bool fail = false;

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) {
    if (fail) return Future.error(Exception('browse failed'));
    return Future.value(seasons[parentId] ?? BrowseResponse());
  }
}

EpisodeInfo _ep(String id, int n) =>
    EpisodeInfo(id: id, title: 'Ep $n', episodeNumber: n, seasonNumber: 1);

/// The last episode of season 1 of a series the plugin lists with two
/// seasons, the second one ('s9', specials) empty.
EpisodeNavState _lastEpisodeOfSeason1() => EpisodeNavState(
      pluginId: 'p',
      episodeIndex: 1,
      seasonIndex: 0,
      episodeList: const ['e0', 'e1'],
      episodeTitles: const ['Ep 1', 'Ep 2'],
      episodeThumbs: const ['', ''],
      allSeasonIds: const ['s1', 's9'],
      allSeasonLabels: const ['1', 'Specials'],
      parentId: 's1',
      seriesPoster: '',
    );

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    repo = _Repo(await SharedPreferences.getInstance());
    repo.seasons['s1'] = BrowseResponse(episodes: [_ep('a', 1), _ep('b', 2)]);
  });

  test('an empty next season stops proposing «prossimo episodio»', () async {
    final nav = _lastEpisodeOfSeason1();
    // Sanity: only the season list says there is more, and the crossing is
    // reachable — s9 browses to an empty response.
    expect(nav.hasNext, isTrue);
    expect(nav.hasPrevious, isTrue);

    expect(await nav.resolveNext(repo), isNull);

    expect(nav.hasNext, isFalse,
        reason: 'the crossing was crossed and found empty: the «prossimo '
            'episodio» button and the countdown banner must not be proposed '
            'again for an episode that cannot advance');
    expect(nav.hasPrevious, isTrue,
        reason: 'a dead end forward must not strand the player backwards');
    expect(nav.episodeList, const ['e0', 'e1'],
        reason: 'the episode list must still describe the episode playing');
    expect(nav.seasonIndex, 0);
    expect(nav.parentId, 's1');
  });

  test('a browse that throws keeps the crossing available', () async {
    repo.fail = true;
    final nav = _lastEpisodeOfSeason1();
    expect(nav.hasNext, isTrue);
    await expectLater(nav.resolveNext(repo), throwsA(isA<Exception>()));
    expect(nav.hasNext, isTrue,
        reason: 'a failed browse is not «the series ended»: marking the state '
            'exhausted on a transient failure would kill next/previous until '
            'the player is restarted (see '
            'test/mobile/episode_season_crossing_failure_fix_test.dart)');
  });

  test('the three consumers say what the TV player says', () {
    expect(File(kTvScreen).readAsStringSync(), contains(kEndOfSeries),
        reason: 'the TV player is the reference behaviour for this state');

    // Desktop and web: resolveNext() returned null.
    for (final entry in {
      kDesktopScreen: '_error =',
      kWebScreen: '_fatalError =',
    }.entries) {
      final body = _body(File(entry.key).readAsStringSync(),
          'Future<void> _goToNextEpisode() async {');
      expect(body, isNotNull, reason: '${entry.key}: no _goToNextEpisode');
      expect(body, contains('target == null'),
          reason: '${entry.key}: sanity, the null target is the empty-season '
              'case');
      expect(body, contains(entry.value),
          reason: '${entry.key}: a «prossimo episodio» press that goes nowhere '
              'must say so instead of switching the spinner off');
      expect(body, contains(kEndOfSeries), reason: entry.key);
      expect(body, contains('_resolvingEpisode = false'),
          reason: '${entry.key}: the spinner still has to come off');
    }

    // Mobile: its own _resolveEpisodeAt, same null step.
    final crossing = _body(File(kMobileScreen).readAsStringSync(),
        'Future<void> _resolveEpisodeAt(');
    expect(crossing, isNotNull, reason: '$kMobileScreen: no _resolveEpisodeAt');
    final nullStep = _body(crossing!, 'if (step == null) {');
    expect(nullStep, isNotNull,
        reason: '$kMobileScreen: no season-boundary branch');
    expect(nullStep, contains('_playbackError ='),
        reason: '$kMobileScreen: a crossing with nowhere to cross to must say '
            'so instead of switching the spinner off');
    expect(nullStep, contains(kEndOfSeries), reason: kMobileScreen);
    expect(nullStep, contains('_resolvingEpisode = false'),
        reason: kMobileScreen);
  });
}
