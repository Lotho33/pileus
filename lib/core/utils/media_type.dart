enum MediaKind { standard, live, music, podcast, vodClip }

MediaKind mediaKindOf(String mediaType) {
  switch (mediaType) {
    case 'live':
      return MediaKind.live;
    case 'music':
      return MediaKind.music;
    case 'podcast':
      return MediaKind.podcast;
    case 'vod_clip':
      return MediaKind.vodClip;
    default:
      return MediaKind.standard;
  }
}

/// Played by ear: artwork instead of a video surface.
bool isAudioMediaType(String mediaType) => switch (mediaKindOf(mediaType)) {
      MediaKind.music || MediaKind.podcast => true,
      _ => false,
    };
