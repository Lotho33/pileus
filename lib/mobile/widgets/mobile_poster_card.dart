import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/motion.dart';
import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/theme/app_theme.dart';
import '../../core/utils/image_sizing.dart';
import '../../core/utils/media_type.dart';
import '../../features/audio/audio_track.dart';
import '../../features/audio/presentation/audio_actions.dart';
import '../../shared/widgets/open_catalog_item.dart';
import '../../features/media/catalog_ranking.dart';
import '../../shared/widgets/card_badge.dart';
import '../../shared/widgets/language_badge.dart';
import '../../shared/widgets/live_card_pills.dart';
import '../mobile_item_sheet.dart';
import '../mobile_live_sheet.dart';
import 'press_scale.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

/// Touch equivalent of the TV [MediaCatalogCard]: tap to open, no focus
/// treatment. `landscape` picks a 16:9 still (live / landscape catalogs)
/// over the default 2:3 poster.
class MobilePosterCard extends StatelessWidget {
  final String pluginId;
  final CatalogItem item;
  final bool landscape;
  final double width;

  const MobilePosterCard({
    super.key,
    required this.pluginId,
    required this.item,
    required this.width,
    this.landscape = false,
  });

  @override
  Widget build(BuildContext context) {
    final ratio = landscape
        ? 16 / 9
        // Song and podcast covers are square: 2:3 cut their sides off.
        : isAudioMediaType(item.mediaType)
            ? 1.0
            : 2 / 3;
    final imgW = cacheWidthFor(context, width);
    final isLive = item.mediaType == 'live';
    final isAudio = isAudioMediaType(item.mediaType);
    return SizedBox(
      width: width,
      child: PressScale(
        onTap: () => isLive
            ? showLiveSheet(context, pluginId, item)
            : isAudio
                ? openAudioItem(context, pluginId, item)
                : openCatalogItem(context, pluginId, item),
        onLongPress: () => isLive
            ? showLiveSheet(context, pluginId, item)
            : !isAudio
                ? showItemSheet(context, pluginId, item)
                : item.isDir
                    ? toggleFavourite(
                        ScaffoldMessenger.of(context), pluginId, item)
                    : showTrackSheet(
                        context, AudioTrack.fromItem(pluginId, item)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: AspectRatio(
                aspectRatio: ratio,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    item.posterUrl.isNotEmpty
                        ? CachedNetworkImage(
                            // Web-only, no-op on every other platform — see image_sizing.dart's
                            // "ImageRenderMethodForWeb.HttpGet" section for why every
                            // CachedNetworkImage call site in the app sets this.
                            imageRenderMethodForWeb:
                                ImageRenderMethodForWeb.HttpGet,
                            imageUrl:
                                posterSrc(item.posterUrl, imgW, proxy: true),
                            memCacheWidth: imgW,
                            fit: BoxFit.cover,
                            fadeInDuration: motionDuration(
                                const Duration(milliseconds: 180)),
                            // Not the package's 1 s: the flat placeholder would stay a
                            // second animated layer under every poster that lands.
                            fadeOutDuration: Duration.zero,
                            placeholder: (_, __) =>
                                const ColoredBox(color: AppTheme.surface2),
                            errorWidget: (_, __, ___) =>
                                _Fallback(live: isLive),
                          )
                        : _Fallback(live: isLive),
                    if (liveCardPill(item) case final pill?)
                      Positioned(top: 6, left: 6, child: pill),
                    Positioned(
                      top: 6,
                      right: 6,
                      child: LanguageBadgePill(
                          lang: item.extra['lang'] ?? '',
                          subs: item.extra['subs'] ?? '',
                          direction: Axis.vertical),
                    ),
                    ...cardBadgeOverlay(catalogItemBadge(item), fontSize: 10),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              item.title,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppTheme.textMid,
                fontSize: 13,
                height: 1.25,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// No picture: an icon, not the title — the title is already right below.
class _Fallback extends StatelessWidget {
  final bool live;
  const _Fallback({required this.live});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppTheme.surface2,
      child: Center(
        child: Icon(
          live ? Icons.live_tv_rounded : Icons.movie_outlined,
          size: 36,
          color: AppTheme.textLow,
        ),
      ),
    );
  }
}
