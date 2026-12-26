import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/grpc/clients/media_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/image_sizing.dart';
import '../../features/player/resolve_and_play.dart';
import '../utils/tap_guard.dart';

/// "Album · 1997 · 4:06" — whatever the plugin knows, empty when nothing.
String musicFacts(DetailsResponse? details) {
  if (details == null || !details.hasMusic()) return '';
  final m = details.music;
  return [
    if (m.album.isNotEmpty) m.album,
    if (m.released.length >= 4) m.released.substring(0, 4),
    if (m.duration.isNotEmpty) m.duration,
  ].join('  ·  ');
}

/// The album art, else the item's own picture.
String musicCoverOf(CatalogItem item, DetailsResponse? details) {
  final art =
      details != null && details.hasMusic() ? details.music.albumArtUrl : '';
  return art.isNotEmpty ? art : item.posterUrl;
}

/// A song's page on phone and desktop: square cover, title, artist, play.
/// None of the film page's parts apply (resume, languages, trailer).
class MusicDetailsView extends StatelessWidget {
  final String pluginId;
  final CatalogItem item;

  /// Null while loading: [item] is then the card's preview.
  final DetailsResponse? details;

  /// Null: the full-screen player.
  final VoidCallback? onPlay;

  const MusicDetailsView({
    super.key,
    required this.pluginId,
    required this.item,
    this.details,
    this.onPlay,
  });

  @override
  Widget build(BuildContext context) {
    final d = details;
    final artist = d != null && d.hasMusic() ? d.music.artist : '';
    final facts = musicFacts(d);
    final cover = musicCoverOf(item, d);
    final side =
        (MediaQuery.sizeOf(context).shortestSide * 0.6).clamp(160.0, 340.0);
    const noCover = ColoredBox(
      color: AppTheme.surface2,
      child: Icon(Icons.music_note_rounded, color: AppTheme.textLow, size: 72),
    );

    return SafeArea(
      child: Stack(
        children: [
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 56, 24, 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: SizedBox.square(
                        dimension: side,
                        child: cover.isEmpty
                            ? noCover
                            : CachedNetworkImage(
                                // Web-only — see image_sizing.dart.
                                imageRenderMethodForWeb:
                                    ImageRenderMethodForWeb.HttpGet,
                                imageUrl: posterSrc(
                                    cover, cacheWidthFor(context, side)),
                                memCacheWidth: cacheWidthFor(context, side),
                                fit: BoxFit.cover,
                                errorWidget: (_, __, ___) => noCover,
                              ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      item.title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: AppTheme.textHigh,
                          fontSize: 22,
                          fontWeight: FontWeight.w800),
                    ),
                    if (artist.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        artist,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: AppTheme.textMid, fontSize: 16),
                      ),
                    ],
                    if (facts.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        facts,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: AppTheme.textLow, fontSize: 13),
                      ),
                    ],
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: onPlay ?? () => resolveAndPlay(
                        context,
                        pluginId,
                        item.id,
                        extra: <String, dynamic>{
                          'mediaType': 'music',
                          'title': item.title,
                          'artist': artist,
                          'poster': cover,
                        },
                      ),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Ascolta'),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size(200, 48)),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: IconButton.filledTonal(
                tooltip: 'Indietro',
                icon: const Icon(Icons.arrow_back),
                onPressed: () {
                  if (!TapGuard.acquire()) return;
                  Navigator.maybePop(context);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
