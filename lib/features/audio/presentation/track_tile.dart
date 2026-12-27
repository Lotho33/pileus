import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/image_sizing.dart';
import '../audio_controller.dart';
import '../audio_downloads.dart';
import '../audio_history.dart';
import '../audio_track.dart';

/// A square cover: cropped to fill (a music video's still is 16:9).
class AudioCover extends StatelessWidget {
  final String url;
  final double size;
  final double radius;
  final bool podcast;
  const AudioCover(this.url,
      {super.key, required this.size, this.radius = 8, this.podcast = false});

  @override
  Widget build(BuildContext context) {
    final w = cacheWidthFor(context, size);
    final empty = ColoredBox(
      color: AppTheme.surface2,
      child: Icon(podcast ? Icons.podcasts_rounded : Icons.music_note_rounded,
          size: size * .42, color: AppTheme.textLow),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.square(
        dimension: size,
        child: url.isEmpty
            ? empty
            : CachedNetworkImage(
                imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
                imageUrl: posterSrc(url, w, proxy: true),
                memCacheWidth: w,
                fit: BoxFit.cover,
                fadeInDuration:
                    motionDuration(const Duration(milliseconds: 150)),
                fadeOutDuration: Duration.zero,
                useOldImageOnUrlChange: true,
                placeholder: (_, __) =>
                    const ColoredBox(color: AppTheme.surface2),
                errorWidget: (_, __, ___) => empty,
              ),
      ),
    );
  }
}

/// One song or episode in a list. The one playing now is tinted.
class TrackTile extends StatelessWidget {
  final AudioTrack track;
  final VoidCallback? onTap;
  final VoidCallback? onMenu;

  /// Its place in a chart or an album, instead of nothing.
  final int? number;

  /// Podcast: how far it was listened to.
  final EpisodeProgress? progress;

  /// Instead of the usual second line: an album or a show in a list.
  final String? caption;
  final bool showCover;
  const TrackTile(
      {super.key,
      required this.track,
      this.onTap,
      this.onMenu,
      this.number,
      this.showCover = true,
      this.progress,
      this.caption});

  @override
  Widget build(BuildContext context) {
    final t = track;
    final p = progress;
    final left = p == null || p.done ? Duration.zero : p.duration - p.position;
    final meta = caption != null
        ? [caption!]
        : t.isPodcast
            ? [
                formatEpisodeDate(t.airDate),
                if (p?.done ?? false)
                  'Ascoltato'
                else if (left > Duration.zero)
                  'Restano ${formatEpisodeLength(left)}'
                else
                  formatEpisodeLength(t.duration),
              ]
            : [
                t.subtitle,
                if (t.duration > Duration.zero) formatTrackTime(t.duration),
              ];
    return ListenableBuilder(
      listenable: Listenable.merge(
          [AudioController.instance.nowPlaying, AudioDownloads.instance]),
      builder: (context, _) {
        // What is on this device (and what is on its way) is marked next to
        // the title; nothing where downloading isn't offered at all.
        final dl = AudioDownloads.instance.offersDownload
            ? AudioDownloads.instance.state(t)
            : AudioDownloadState.absent;
        final now = AudioController.instance.track;
        final on = now?.id == t.id && now?.pluginId == t.pluginId;
        return InkWell(
          onTap: onTap,
          onLongPress: onMenu,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 7, 4, 7),
            child: Row(children: [
              if (number != null)
                SizedBox(
                  width: 28,
                  child: Text('$number',
                      style: const TextStyle(
                          color: AppTheme.textLow,
                          fontSize: 14,
                          fontWeight: FontWeight.w700)),
                ),
              if (showCover) ...[
                AudioCover(t.cover, size: 50, radius: 6, podcast: t.isPodcast),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(children: [
                      Expanded(
                        child: Text(t.title,
                            maxLines: t.isPodcast ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color:
                                    on ? AppTheme.primary : AppTheme.textHigh,
                                fontSize: 14,
                                height: 1.25,
                                fontWeight: FontWeight.w600)),
                      ),
                      if (dl.isDownloaded)
                        const Padding(
                          padding: EdgeInsets.only(left: 5),
                          child: Icon(Icons.download_done_rounded,
                              size: 14, color: AppTheme.primary),
                        )
                      else if (dl.isInProgress)
                        const Padding(
                          padding: EdgeInsets.only(left: 5),
                          child: Icon(Icons.download_rounded,
                              size: 14, color: AppTheme.textMid),
                        ),
                    ]),
                    const SizedBox(height: 2),
                    Text(meta.where((s) => s.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AppTheme.textLow, fontSize: 12)),
                    if (p != null && !p.done)
                      Padding(
                        padding: const EdgeInsets.only(top: 6, right: 12),
                        child: LinearProgressIndicator(
                            value: p.fraction,
                            minHeight: 2,
                            backgroundColor: AppTheme.surface2,
                            color: AppTheme.primary),
                      ),
                  ],
                ),
              ),
              if (onMenu != null)
                IconButton(
                  onPressed: onMenu,
                  tooltip: 'Altro',
                  icon: const Icon(Icons.more_vert_rounded,
                      color: AppTheme.textMid, size: 20),
                )
              else
                const SizedBox(width: 12),
            ]),
          ),
        );
      },
    );
  }
}
