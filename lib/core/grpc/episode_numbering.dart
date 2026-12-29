import 'generated/media.pb.dart' show EpisodeNumbering;

export 'generated/media.pb.dart' show EpisodeNumbering;

/// How each series counts its episodes, as the server last said
/// (EpisodeNumbering in media.proto), keyed by plugin and series id.
///
/// Noted where the answers come in (details, catalog, Continue Watching, new
/// episodes, calendar, downloads: see MediaGrpcClient) and read where only
/// the series is known: the player's overlay and the progress it saves, the
/// download it creates. In memory only: every screen that leads to an
/// episode loads one of those answers first.
class EpisodeNumberings {
  EpisodeNumberings._();

  static final _byKey = <String, EpisodeNumbering>{};

  static String _key(String pluginId, String seriesId) =>
      '$pluginId\u0000$seriesId';

  /// Remembers [n] for the series; UNSPECIFIED never overwrites a known
  /// value (same rule as the server's progress merge).
  static void note(String pluginId, String seriesId, EpisodeNumbering n) {
    if (n == EpisodeNumbering.EPISODE_NUMBERING_UNSPECIFIED ||
        pluginId.isEmpty ||
        seriesId.isEmpty) {
      return;
    }
    _byKey[_key(pluginId, seriesId)] = n;
  }

  static EpisodeNumbering of(String pluginId, String seriesId) =>
      _byKey[_key(pluginId, seriesId)] ??
      EpisodeNumbering.EPISODE_NUMBERING_UNSPECIFIED;

  /// [a] unless it's UNSPECIFIED, then what's known for the series.
  static EpisodeNumbering or(
          EpisodeNumbering a, String pluginId, String seriesId) =>
      a != EpisodeNumbering.EPISODE_NUMBERING_UNSPECIFIED
          ? a
          : of(pluginId, seriesId);

  /// Drops everything remembered — the answers belong to one server's catalog,
  /// and rebuildGrpcClients clears them on a server switch.
  static void clear() => _byKey.clear();
}
