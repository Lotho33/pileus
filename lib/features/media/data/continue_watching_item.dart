import '../../../core/grpc/episode_numbering.dart';

class ContinueWatchingItem {
  final String providerID;
  final String playableID;
  final String parentID;
  final String title;
  final String poster;
  final double progressTime;
  final double totalTime;
  // When the server stored this row (`last_updated`). Null when it sent
  // nothing readable: a resume point is then picked without knowing which
  // of the two devices wrote last, see AudioController._resumePoint.
  final DateTime? lastUpdated;
  // rating/genres/plot/year: persisted server-side (watch_history columns,
  // see UpsertProgress) — come back from GetContinueWatching itself, not
  // re-fetched. durationSeconds has no server column and stays
  // local/in-session only, populated from GetDetails at play time.
  //
  // showTitle: the series name for an episode ("" for a movie). Rides in the
  // ProgressRequest.navigation_context field both ways — `title` is the thing
  // you're watching now ("Episodio 5"), showTitle is the show it belongs to,
  // rendered as a small overline on the card.
  final String showTitle;
  final String plot;
  final double rating;
  final List<String> genres;
  final int year;
  final int durationSeconds;
  // 0 for a movie/non-episodic item, or when the plugin never sent them —
  // persisted server-side same as rating/genres/plot/year (watch_history's
  // season_number/episode_number columns). The real "S{x}/E{y}" numbers,
  // never a list position.
  final int seasonNumber;
  final int episodeNumber;
  // How the series counts its episodes (as last saved with the progress):
  // ABSOLUTE makes the badge "Ep. 350", not "S4 · E350" — episodeBadge().
  final EpisodeNumbering episodeNumbering;
  // "new_episode" when the series got an episode after this profile last
  // watched it (the server's daily check); '' otherwise — card_badge.dart.
  final String badge;

  const ContinueWatchingItem({
    required this.providerID,
    required this.playableID,
    required this.parentID,
    required this.title,
    required this.poster,
    required this.progressTime,
    required this.totalTime,
    this.lastUpdated,
    this.showTitle = '',
    this.plot = '',
    this.rating = 0.0,
    this.genres = const [],
    this.year = 0,
    this.durationSeconds = 0,
    this.seasonNumber = 0,
    this.episodeNumber = 0,
    this.episodeNumbering = EpisodeNumbering.EPISODE_NUMBERING_UNSPECIFIED,
    this.badge = '',
  });

  /// A row's stamp as it comes from the server (`last_updated`). SQLite's
  /// CURRENT_TIMESTAMP is UTC and carries no zone designator
  /// ("2026-01-02 03:04:05"); a stamp that states its zone is taken as it
  /// states it. Null when nothing readable arrives: an assumed zone would be
  /// hours off, and an hour off decides which point wins.
  static DateTime? parseStamp(String? raw) {
    final s = raw?.trim() ?? '';
    if (s.isEmpty) return null;
    final at = DateTime.tryParse(s);
    if (at == null) return null;
    return at.isUtc
        ? at
        : DateTime.utc(
            at.year, at.month, at.day, at.hour, at.minute, at.second);
  }

  double get progressFraction =>
      totalTime > 0 ? (progressTime / totalTime).clamp(0.0, 1.0) : 0.0;
}
