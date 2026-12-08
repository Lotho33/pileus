import '../../core/grpc/generated/media.pb.dart' show SeasonInfo, SeasonKind;

/// The pill of season [i]: the plugin's own label; a block of episodes
/// (SeasonKind EPISODE_RANGE) as "Ep. 101–200"; "Stagione N" otherwise.
/// Same on TV, mobile and desktop (and Vega's details/format.ts).
String seasonLabelOf(SeasonInfo s, int i) {
  if (s.label.isNotEmpty) return s.label;
  if (s.kind == SeasonKind.SEASON_KIND_EPISODE_RANGE &&
      s.firstEpisode > 0 &&
      s.lastEpisode > 0) {
    return 'Ep. ${s.firstEpisode}–${s.lastEpisode}';
  }
  return s.number > 0 ? 'Stagione ${s.number}' : 'Gruppo ${i + 1}';
}
