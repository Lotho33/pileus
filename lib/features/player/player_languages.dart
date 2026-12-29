import '../../core/di/injection.dart' show getIt;
import '../../core/grpc/clients/media_client.dart' show StreamSource;
import '../media/data/media_repository.dart';

/// The language versions (sources) of what's playing, for the player's
/// "Lingua" menu. Once per title: loading is a no-op until the media
/// changes. Was the same few lines in all four player screens.
class PlayerLanguages {
  List<StreamSource> sources = const [];
  String? loadedFor;

  /// The id whose versions the menu lists: the episode's own, from the
  /// player's list. A Continue Watching resume opens on a *stream* id
  /// ([mediaId]) and learns the episode only when the list arrives: asked
  /// with the stream id, a plugin answers with ids that carry the language
  /// twice, and none of them plays.
  static String itemOf(String mediaId, List<String> episodes, int index) =>
      index >= 0 && index < episodes.length ? episodes[index] : mediaId;

  /// True when the sources were (re)loaded — the screen may need a rebuild.
  /// A failure leaves the menu as it was and is retried on the next call.
  ///
  /// [playing]: the stream on screen. When [mediaId] is that same id, its
  /// answer counts only if it lists the stream itself (see [itemOf]).
  Future<bool> load(String pluginId, String mediaId, {String? playing}) async {
    if (loadedFor == mediaId) return false;
    try {
      final r = await getIt<MediaRepository>().getStreams(pluginId, mediaId);
      if (mediaId == playing && !r.sources.any((s) => s.id == playing)) {
        return false;
      }
      sources = r.sources;
      loadedFor = mediaId;
      return true;
    } catch (_) {
      return false;
    }
  }
}
