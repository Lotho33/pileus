/// Session cache for the player's prev/next episode list, keyed
/// `"<pluginId> <parentId>"`. Building one list can take several sequential
/// `browse()` calls (walking season directories). The stored list is one
/// season's, so `resolvePlaybackEpisodes` only reuses it for a resume whose
/// episode is in it — a resume from another season of the same series
/// re-walks instead of being served the wrong season.
///
/// It is **session-scoped, not app-lifetime**: the lists belong to one
/// server's catalog. [clearPlaybackEpisodeCache] is called from
/// `rebuildGrpcClients` on a server switch so a "Cambia server" doesn't leave
/// the next player showing the previous server's episode ids.
final Map<
    String,
    List<
        ({
          String id,
          String title,
          String thumb,
          int episodeNumber,
          int seasonNumber
        })>> playbackEpisodeCache = {};

void clearPlaybackEpisodeCache() => playbackEpisodeCache.clear();
