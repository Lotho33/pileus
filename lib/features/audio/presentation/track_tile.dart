import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/image_sizing.dart';
import '../audio_controller.dart';
import '../audio_downloads.dart';
import '../audio_history.dart';
import '../audio_track.dart';
import 'audio_host.dart';
import 'audio_motion.dart';
import 'episode.dart' show episodeFacts;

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
                    AppScale.motion(const Duration(milliseconds: 150)),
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

  /// Dragged sideways it goes to the queue. Not where the list itself is
  /// dragged that way.
  final bool swipe;
  const TrackTile(
      {super.key,
      required this.track,
      this.onTap,
      this.onMenu,
      this.number,
      this.showCover = true,
      this.swipe = false,
      this.progress,
      this.caption});

  @override
  Widget build(BuildContext context) {
    final t = track;
    final p = progress;
    final meta = caption != null
        ? [caption!]
        : t.isPodcast
            ? [episodeFacts(t, p)]
            : [
                t.subtitle,
                if (t.duration > Duration.zero) formatTrackTime(t.duration),
              ];
    final row = ListenableBuilder(
      listenable: AudioController.instance.nowPlaying,
      builder: (context, _) {
        final now = AudioController.instance.track;
        final on = now?.id == t.id && now?.pluginId == t.pluginId;
        return InkWell(
          onTap: onTap,
          onLongPress: onMenu,
          onSecondaryTap: AudioPageHost.of(context) == null ? null : onMenu,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 7, 4, 7),
            child: Row(children: [
              if (number != null)
                SizedBox(
                  width: 28,
                  child: on && !showCover
                      ? const Align(
                          alignment: Alignment.centerLeft,
                          child: PlayingBars(size: 16))
                      : Text('$number',
                          style: const TextStyle(
                              color: AppTheme.textLow,
                              fontSize: 14,
                              fontWeight: FontWeight.w700)),
                ),
              if (showCover) ...[
                PlayingCover(
                    on: on,
                    size: 50,
                    child: AudioCover(t.cover,
                        size: 50, radius: 6, podcast: t.isPodcast)),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(t.title,
                        maxLines: t.isPodcast ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: on ? AppTheme.primary : AppTheme.textHigh,
                            fontSize: 14,
                            height: 1.25,
                            fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Row(children: [
                      DownloadMark(t),
                      Flexible(
                        child: Text(meta.where((s) => s.isNotEmpty).join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: AppTheme.textLow, fontSize: 12)),
                      ),
                    ]),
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
    return swipe ? SwipeToQueue(track: t, child: row) : row;
  }
}

/// Before a track's second line: it is on this device, or on its way.
class DownloadMark extends StatelessWidget {
  final AudioTrack track;
  const DownloadMark(this.track, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AudioDownloads.instance,
        builder: (_, __) {
          final (icon, color, label) =
              switch (AudioDownloads.instance.stateOf(track)) {
            AudioDownloadState.none => (null, AppTheme.textLow, ''),
            AudioDownloadState.waiting => (
                Icons.downloading_rounded,
                AppTheme.textMid,
                'Download in corso'
              ),
            AudioDownloadState.ready => (
                Icons.download_done_rounded,
                AppTheme.primary,
                'Scaricato'
              ),
            AudioDownloadState.failed => (
                Icons.error_outline_rounded,
                const Color(0xFFFFB4AB),
                'Download non riuscito'
              ),
          };
          return icon == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child:
                      Icon(icon, size: 15, color: color, semanticLabel: label));
        },
      );
}

/// A row's cover, with the moving bars over it while it plays.
class PlayingCover extends StatelessWidget {
  final bool on;
  final double size;
  final Widget child;
  const PlayingCover(
      {super.key, required this.on, required this.size, required this.child});

  @override
  Widget build(BuildContext context) => Stack(children: [
        child,
        if (on)
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(5)),
              child: Center(
                  child: PlayingBars(size: size * .38, color: Colors.white)),
            ),
          ),
      ]);
}
