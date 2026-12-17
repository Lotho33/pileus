import '../../core/grpc/clients/media_client.dart';

// The remote control's profile rule and images, shared by the phone
// (remote_control_screen.dart, remote_cast.dart) and the TV's player.

/// Whether a phone may see and drive a TV with [a].
bool remoteAccessAllowed(RemoteAccess a) =>
    a == RemoteAccess.REMOTE_ACCESS_UNSPECIFIED ||
    a == RemoteAccess.REMOTE_ACCESS_OPEN ||
    a == RemoteAccess.REMOTE_ACCESS_GRANTED;

/// The phone remote's landscape image: the TV's backdrop (the episode
/// still, else the title's), the poster as a fallback.
String remoteArt(RemotePlayerState s) =>
    s.backdrop.isNotEmpty ? s.backdrop : s.poster;

/// RemotePlay.backdrop: the episode's still, else the title's backdrop,
/// else the series' horizontal cover; "" = none (the TV and the phone fall
/// back to the poster).
String remoteBackdrop({
  required String episodeThumb,
  required String backdrop,
  required String seriesCoverUrl,
}) {
  if (episodeThumb.isNotEmpty) return episodeThumb;
  if (backdrop.isNotEmpty) return backdrop;
  return seriesCoverUrl;
}
