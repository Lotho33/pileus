import '../media/data/media_repository.dart';
import 'models/playback_args.dart';
import 'playback_episode_list.dart';

/// One season's episodes, as parallel lists (the shape every player keeps).
class SeasonEpisodes {
  final List<String> ids;
  final List<String> titles;
  final List<String> thumbs;
  final List<int> episodeNumbers;
  final List<int> seasonNumbers;

  const SeasonEpisodes({
    required this.ids,
    required this.titles,
    required this.thumbs,
    required this.episodeNumbers,
    required this.seasonNumbers,
  });
}

/// The episodes of season directory [seasonId], or null when it has none —
/// what every player needs to cross a season boundary (next episode after
/// the last one, previous before the first).
///
/// Episodes-first, items-as-fallback: a season-directory browse returns real
/// episode data (title, thumbnail, …) in `episodes` — mycelium only routes
/// media tagged as an episode there (see mycelium-core's
/// lua_pipeline.go:Browse), `items` holds everything else. Reading `items`
/// for a properly-tagged season got an empty-or-wrong list: the switch
/// silently did nothing, or the Continue Watching entry got a generic title
/// and no poster.
///
/// Times out after [seasonBrowseTimeout]: a hung browse would otherwise
/// leave the player's "changing episode" spinner up forever (callers only
/// catch errors).
Future<SeasonEpisodes?> loadSeasonEpisodes(
    MediaRepository repo, String pluginId, String seasonId) async {
  // Cached like the details screen's read of the same season directory: a
  // series' seasons are static, and the player often asks for one it already
  // has (crossing back, or a resume of a season it just loaded).
  final res = await repo
      .browse(pluginId, seasonId, '', cache: true)
      .timeout(seasonBrowseTimeout);
  final eps = episodesOf(res);
  if (eps.isEmpty) return null;
  return SeasonEpisodes(
    ids: [for (final e in eps) e.id],
    titles: [for (final e in eps) e.title],
    thumbs: [for (final e in eps) e.thumb],
    episodeNumbers: [for (final e in eps) e.episodeNumber],
    seasonNumbers: [for (final e in eps) e.seasonNumber],
  );
}

const seasonBrowseTimeout = Duration(seconds: 20);

/// Stepping past either end of the season a player holds: the adjacent
/// season's episodes and where to land in it.
class SeasonStep {
  final int seasonIndex;
  final SeasonEpisodes episodes;

  /// The first episode going forward, the last one going back.
  final int episodeIndex;

  const SeasonStep({
    required this.seasonIndex,
    required this.episodes,
    required this.episodeIndex,
  });
}

/// The season after (or before) [seasonIndex] in [allSeasonIds], loaded —
/// null when there is none or it has no episodes. The season-boundary half
/// of "next/previous episode", shared by every player.
Future<SeasonStep?> stepToAdjacentSeason(
  MediaRepository repo, {
  required String pluginId,
  required List<String> allSeasonIds,
  required int seasonIndex,
  required bool forward,
}) async {
  final newSeasonIndex = forward ? seasonIndex + 1 : seasonIndex - 1;
  if (allSeasonIds.isEmpty ||
      newSeasonIndex < 0 ||
      newSeasonIndex >= allSeasonIds.length) {
    return null;
  }
  final eps =
      await loadSeasonEpisodes(repo, pluginId, allSeasonIds[newSeasonIndex]);
  if (eps == null) return null;
  return SeasonStep(
    seasonIndex: newSeasonIndex,
    episodes: eps,
    episodeIndex: forward ? 0 : eps.ids.length - 1,
  );
}

/// Resolves the next/previous episode across season boundaries — same
/// strategy as the TV player's `_resolveEpisodeAt`
/// (`presentation/playback_screen/view.dart`), rewritten standalone so
/// desktop/web can gain episode navigation without touching that screen's
/// mature, battle-tested state machine (or mobile's own separate copy,
/// which also has prefetch layered on top).
///
/// Deliberately dumb about how the resolved episode's stream actually gets
/// opened: the caller dispatches the same `PlaybackBloc` events
/// (`InitializeVideoEvent`/`SelectStreamEvent`) its own "cold" initial load
/// already uses — this class only figures out *which* episode is next/
/// previous and keeps the season-crossing bookkeeping (`allSeasonIds`/
/// `allSeasonLabels`/`episodeList`) in sync as it resolves across seasons.
class EpisodeNavState {
  final String pluginId;
  int episodeIndex;
  int seasonIndex;
  List<String> episodeList;
  List<String> episodeTitles;
  // Parallel to episodeList/episodeTitles — see PlaybackArgs.episodeThumbs
  // and episode_poster.dart's posterForEpisode() for why this exists (the
  // Continue Watching cover must track the *current* episode, not whichever
  // one the session launched with).
  List<String> episodeThumbs;
  // Parallel to episodeList — the real "S{x} · E{y}" numbers (not the list
  // *index*, which is just position and can differ from the plugin's own
  // numbering, e.g. specials). 0 means "unknown". See
  // PlaybackArgs.episodeNumbers/seasonNumbers.
  List<int> episodeNumbers;
  List<int> seasonNumbers;
  final List<String> allSeasonIds;
  final List<String> allSeasonLabels;
  String parentId;
  final String seriesPoster;
  // Series' own horizontal extra['cover_url'] — see PlaybackArgs.seriesCoverUrl
  // and episode_poster.dart's posterForEpisode() (tried before seriesPoster).
  final String seriesCoverUrl;

  EpisodeNavState({
    required this.pluginId,
    required this.episodeIndex,
    required this.seasonIndex,
    required this.episodeList,
    required this.episodeTitles,
    required this.episodeThumbs,
    required this.allSeasonIds,
    required this.allSeasonLabels,
    required this.parentId,
    required this.seriesPoster,
    this.seriesCoverUrl = '',
    this.episodeNumbers = const [],
    this.seasonNumbers = const [],
  });

  factory EpisodeNavState.fromArgs(PlaybackArgs args) => EpisodeNavState(
        pluginId: args.epPluginId,
        episodeIndex: args.episodeIndex,
        seasonIndex: args.seasonIndex,
        episodeList: List<String>.of(args.episodeList),
        episodeTitles: List<String>.of(args.episodeTitles),
        episodeThumbs: List<String>.of(args.episodeThumbs),
        episodeNumbers: List<int>.of(args.episodeNumbers),
        seasonNumbers: List<int>.of(args.seasonNumbers),
        allSeasonIds: List<String>.of(args.allSeasonIds),
        allSeasonLabels: List<String>.of(args.allSeasonLabels),
        parentId: args.parentId,
        seriesPoster:
            args.seriesPoster.isNotEmpty ? args.seriesPoster : args.poster,
        seriesCoverUrl: args.seriesCoverUrl,
      );

  /// This episode's real number, or 0 if unknown/out of range — never the
  /// list *index* (see the field doc comment).
  int get currentEpisodeNumber =>
      episodeIndex >= 0 && episodeIndex < episodeNumbers.length
          ? episodeNumbers[episodeIndex]
          : 0;
  int get currentSeasonNumber =>
      episodeIndex >= 0 && episodeIndex < seasonNumbers.length
          ? seasonNumbers[episodeIndex]
          : 0;

  /// Whether there's any episode list to navigate at all — false for a
  /// movie/single item (`episodeIndex == -1`, the `PlaybackArgs` default).
  bool get isEpisodic => episodeIndex >= 0 && episodeList.isNotEmpty;

  // A forward crossing that was crossed and found to hold no episodes — see
  // _resolveAt. Never cleared: nothing rebuilds the lists inside a session.
  bool _nextSeasonExhausted = false;

  bool get hasNext =>
      isEpisodic &&
      !_nextSeasonExhausted &&
      (episodeIndex + 1 < episodeList.length ||
          seasonIndex + 1 < allSeasonIds.length);

  bool get hasPrevious => isEpisodic && (episodeIndex > 0 || seasonIndex > 0);

  /// Adopts a list rebuilt by [resolvePlaybackEpisodes] when the launch
  /// carried none (a Continue Watching resume), positioned on [currentId].
  /// False — nothing changed — when there already is a list or the playing
  /// episode isn't in it.
  bool adoptResolved(List<PlaybackEpisode> eps,
      {required String currentId, required String target}) {
    if (episodeList.isNotEmpty) return false;
    final idx = matchPlaybackEpisode(eps, currentId: currentId, target: target);
    if (idx < 0) return false;
    episodeList = [for (final e in eps) e.id];
    episodeTitles = [for (final e in eps) e.title];
    episodeThumbs = [for (final e in eps) e.thumb];
    episodeNumbers = [for (final e in eps) e.episodeNumber];
    seasonNumbers = [for (final e in eps) e.seasonNumber];
    episodeIndex = idx;
    return true;
  }

  Future<EpisodeNavTarget?> resolveNext(MediaRepository repo) =>
      _resolveAt(repo, episodeIndex + 1);

  Future<EpisodeNavTarget?> resolvePrevious(MediaRepository repo) =>
      _resolveAt(repo, episodeIndex - 1);

  Future<EpisodeNavTarget?> _resolveAt(
      MediaRepository repo, int wantedIndex) async {
    if (!isEpisodic) return null;
    var list = episodeList;
    var titles = episodeTitles;
    var thumbs = episodeThumbs;
    var epNums = episodeNumbers;
    var seasonNums = seasonNumbers;
    var newSeasonIndex = seasonIndex;
    var newParentId = parentId;
    var newIndex = wantedIndex;

    if (newIndex < 0 || newIndex >= list.length) {
      final step = await stepToAdjacentSeason(
        repo,
        pluginId: pluginId,
        allSeasonIds: allSeasonIds,
        seasonIndex: seasonIndex,
        forward: newIndex >= 0,
      );
      if (step == null) {
        // Nothing to cross to: the adjacent season holds no episodes, or the
        // list has no further season. Remember it forward-only — the callers
        // gate their button/banner on hasNext, and offering a crossing that
        // was already crossed and found empty is what made «prossimo episodio»
        // do nothing. A browse that *throws* never reaches here: the throw
        // propagates and the crossing stays available.
        if (newIndex >= 0) _nextSeasonExhausted = true;
        return null;
      }
      final eps = step.episodes;
      newSeasonIndex = step.seasonIndex;
      newParentId = allSeasonIds[newSeasonIndex];
      list = eps.ids;
      titles = eps.titles;
      thumbs = eps.thumbs;
      epNums = eps.episodeNumbers;
      seasonNums = eps.seasonNumbers;
      newIndex = step.episodeIndex;
    }
    if (newIndex < 0 || newIndex >= list.length) return null;

    // Commit so a subsequent resolveNext/resolvePrevious continues from here.
    episodeIndex = newIndex;
    seasonIndex = newSeasonIndex;
    episodeList = list;
    episodeTitles = titles;
    episodeThumbs = thumbs;
    episodeNumbers = epNums;
    seasonNumbers = seasonNums;
    parentId = newParentId;

    return EpisodeNavTarget(
      mediaId: list[newIndex],
      title: newIndex < titles.length ? titles[newIndex] : '',
      episodeIndex: newIndex,
      seasonIndex: newSeasonIndex,
      episodeList: list,
      episodeTitles: titles,
      episodeThumbs: thumbs,
      episodeNumbers: epNums,
      seasonNumbers: seasonNums,
      seriesPoster: seriesPoster,
      allSeasonIds: allSeasonIds,
      allSeasonLabels: allSeasonLabels,
      parentId: newParentId,
    );
  }
}

/// A resolved navigation target — enough to both dispatch a stream request
/// (`mediaId`) and update the caller's own copy of the episode/season
/// bookkeeping for next time.
class EpisodeNavTarget {
  final String mediaId;
  final String title;
  final int episodeIndex;
  final int seasonIndex;
  final List<String> episodeList;
  final List<String> episodeTitles;
  final List<String> episodeThumbs;
  final List<int> episodeNumbers;
  final List<int> seasonNumbers;
  final String seriesPoster;
  final List<String> allSeasonIds;
  final List<String> allSeasonLabels;
  final String parentId;

  const EpisodeNavTarget({
    required this.mediaId,
    required this.title,
    required this.episodeIndex,
    required this.seasonIndex,
    required this.episodeList,
    required this.episodeTitles,
    required this.episodeThumbs,
    required this.seriesPoster,
    required this.allSeasonIds,
    required this.allSeasonLabels,
    required this.parentId,
    this.episodeNumbers = const [],
    this.seasonNumbers = const [],
  });
}
