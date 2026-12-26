import '../../core/grpc/clients/media_client.dart'
    show BrowseResponse, DetailsResponse;
import '../media/data/media_repository.dart';
import 'playback_episode_cache.dart';

/// One episode as every player keeps it (the shape of [playbackEpisodeCache]).
typedef PlaybackEpisode = ({
  String id,
  String title,
  String thumb,
  int episodeNumber,
  int seasonNumber
});

/// A browse answer's playable episodes. Episodes-first, items-as-fallback —
/// see episode_nav.dart's loadSeasonEpisodes for why `episodes` wins.
List<PlaybackEpisode> episodesOf(BrowseResponse res) => res.episodes.isNotEmpty
    ? [
        for (final e in res.episodes)
          (
            id: e.id,
            title: e.title,
            thumb: e.thumbnailUrl,
            episodeNumber: e.episodeNumber,
            seasonNumber: e.seasonNumber,
          )
      ]
    : [
        for (final i in res.items)
          if (!i.isDir)
            (
              id: i.id,
              title: i.title,
              thumb: i.posterUrl,
              episodeNumber: i.episodeNumber,
              seasonNumber: i.seasonNumber,
            )
      ];

/// Normalized title used to find the playing episode in a list.
String episodeMatchKey(String? title) => (title ?? '').trim().toLowerCase();

/// Whether [eps] — **one season's** episodes — may answer a resume that knows
/// it is in season [seasonNumber]. A list the plugin tagged with *another*
/// season can never hold that episode, however its titles read: plugins name
/// every season's episodes «Episodio N», so a title match alone lands on the
/// first season and the player then shows, advances and stores that season's
/// episode. 0 (a row whose season was never numbered) and a list the plugin
/// left untagged carry no season, so they stay usable — the title match is
/// all there is to go on then.
bool _holdsResumeSeason(List<PlaybackEpisode> eps, int seasonNumber) =>
    seasonNumber <= 0 ||
    !eps.any((e) => e.seasonNumber > 0 && e.seasonNumber != seasonNumber);

/// Rebuilds the episode list around what's playing when the launch didn't
/// carry one — a Continue Watching tap only knows the episode and its
/// parent. Was copied identically in the TV and mobile players (and missing
/// on desktop/web, where a resume therefore had no prev/next/auto-advance).
///
/// [target] is [episodeMatchKey] of the playing title. A parent that is a
/// list of season directories is walked until one holds [target], capped at
/// 8 sequential browses (a deep series would otherwise stall right after
/// playback starts; prev/next is a convenience). [seasonNumber] is the season
/// the resumed episode belongs to (the CW row's own, 0 when unknown): a
/// directory tagged with a different season is passed over even when its
/// episodes carry [target]'s title — see [_holdsResumeSeason]. [cancelled] is
/// checked between browses — the screen may be gone. Null when nothing usable
/// (< 2 episodes) was found. Results are kept in [playbackEpisodeCache].
Future<List<PlaybackEpisode>?> resolvePlaybackEpisodes(
  MediaRepository repo, {
  required String pluginId,
  required String parentId,
  required String target,
  int seasonNumber = 0,
  bool Function()? cancelled,
}) async {
  final cacheKey = '$pluginId $parentId';
  final cached = playbackEpisodeCache[cacheKey];
  // The cached list holds **one season** — the walk below stops at the first
  // directory holding [target] — so a resume from another season of the same
  // series must not be answered with it: the caller's match would fail and the
  // player would end up with no prev/next at all. An empty [target] carries no
  // season to check, so it keeps reusing the list.
  if (cached != null &&
      cached.length >= 2 &&
      _holdsResumeSeason(cached, seasonNumber) &&
      (target.isEmpty ||
          cached.any((e) => episodeMatchKey(e.title) == target))) {
    return cached;
  }

  // Both browses are cached: the details screen already read the season the
  // walk lands on, and a series' season directories are static.
  final res = await repo.browse(pluginId, parentId, '', cache: true);
  if (cancelled?.call() ?? false) return null;
  var eps = episodesOf(res);
  if (eps.length < 2) {
    for (final s in res.items.where((i) => i.isDir).take(8)) {
      if (cancelled?.call() ?? false) return null;
      final se = episodesOf(await repo.browse(pluginId, s.id, '', cache: true));
      if (se.length > 1 &&
          _holdsResumeSeason(se, seasonNumber) &&
          (target.isEmpty ||
              se.any((e) => episodeMatchKey(e.title) == target))) {
        eps = se;
        break;
      }
    }
  }
  if (eps.length < 2) return null;
  playbackEpisodeCache[cacheKey] = eps;
  return eps;
}

/// A series' season directories in GetDetails order, plus the index of the
/// season the player is already in — everything a season crossing needs
/// (episode_nav.dart's stepToAdjacentSeason).
class PlaybackSeasons {
  final List<String> ids;
  final List<String> labels;

  /// Position of the current season in [ids].
  final int seasonIndex;

  const PlaybackSeasons({
    required this.ids,
    required this.labels,
    required this.seasonIndex,
  });
}

/// [PlaybackSeasons] of a series' GetDetails answer, or null when it isn't a
/// series with season directories.
///
/// The twin of [resolvePlaybackEpisodes]'s gap: that rebuild holds one season
/// (a Continue Watching resume carries no `allSeasonIds` — see
/// continueWatchingPlayerExtra), so past its last entry the player had neither
/// a "next episode" nor anywhere to cross to. This is the lookup that fills
/// the list back in, the same one cw_advance.dart's _findNext uses.
///
/// [currentSeasonNumber] is the playing episode's own season number (0 when
/// the plugin never tagged it): it picks the season the player is in, so
/// "next" from the last episode of season 2 doesn't jump back to season 1.
PlaybackSeasons? seasonsOfDetails(DetailsResponse res,
    {int currentSeasonNumber = 0}) {
  if (!res.hasSeries()) return null;
  final seasons = [
    for (final s in res.series.seasons)
      if (s.directoryId.isNotEmpty) s
  ];
  if (seasons.isEmpty) return null;
  final idx = currentSeasonNumber > 0
      ? seasons.indexWhere((s) => s.number == currentSeasonNumber)
      : 0;
  return PlaybackSeasons(
    ids: [for (final s in seasons) s.directoryId],
    labels: [for (final s in seasons) s.label],
    seasonIndex: idx < 0 ? 0 : idx,
  );
}

/// Index of the playing episode in [eps], or -1. [currentId] may be a
/// resolved stream id rather than the bare episode id, hence the title and
/// then the loose-containment fallbacks — the latter only for ids long
/// enough to be a real token (a bare "1" is a substring of almost every
/// stream URL: the unguarded check matched episode 1 for nearly every
/// Continue Watching tap).
int matchPlaybackEpisode(List<PlaybackEpisode> eps,
    {required String currentId, required String target}) {
  var idx = eps.indexWhere((e) => e.id == currentId);
  if (idx < 0 && target.isNotEmpty) {
    idx = eps.indexWhere((e) => episodeMatchKey(e.title) == target);
  }
  if (idx < 0) {
    idx = eps.indexWhere((e) => e.id.length >= 8 && currentId.contains(e.id));
  }
  return idx;
}
