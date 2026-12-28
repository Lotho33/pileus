import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/motion.dart';
import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/theme/app_theme.dart';
import '../../core/utils/image_sizing.dart';
import '../../core/utils/media_type.dart';
import '../../features/audio/audio_track.dart' show audioCaption;
import '../../features/player/episode_poster.dart';
import '../../features/player/resolve_and_play.dart';
import '../../shared/widgets/open_catalog_item.dart';
import '../../features/media/catalog_ranking.dart';
import '../../shared/widgets/card_badge.dart';
import '../../shared/widgets/language_badge.dart';
import '../../shared/widgets/live_card_pills.dart';
import 'desktop_dialogs.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

/// Point-and-click catalog card for the desktop rows. Hover lifts and scales
/// it and fades in a Play / Info overlay; left-click opens details,
/// right-click (or the ⋯ affordance) opens the quick-info panel. Live events
/// have a single surface (the live panel) — no separate info vs play.
class DesktopCard extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;
  final double width;
  final bool landscape;
  final double titleSize;

  /// Fixed height for the caption block (2 lines) — computed by the caller
  /// with the active text scale so the row height math can't be off.
  final double captionHeight;

  const DesktopCard({
    super.key,
    required this.pluginId,
    required this.item,
    required this.width,
    this.landscape = false,
    this.titleSize = 13.5,
    this.captionHeight = 40,
  });

  @override
  State<DesktopCard> createState() => _DesktopCardState();
}

class _DesktopCardState extends State<DesktopCard> {
  bool _hover = false;

  bool get _isLive => widget.item.mediaType == 'live';

  void _open() => _isLive
      ? showDesktopLiveDialog(context, widget.pluginId, widget.item)
      : openCatalogItem(context, widget.pluginId, widget.item);

  void _play() {
    final mt = widget.item.mediaType;
    if (_isLive) {
      showDesktopLiveDialog(context, widget.pluginId, widget.item);
    } else if (mt == 'movie' || mt == 'episode') {
      resolveAndPlay(
        context,
        widget.pluginId,
        widget.item.id,
        extra: {
          'title': widget.item.title,
          // See posterForMovie() — for a movie, the CW poster must be the
          // horizontal extra['cover_url'] when the plugin has one, never
          // the plain backdrop/vertical poster. No _enrich() call here to
          // get the movie's own fanartUrl, so extra['fanart_url'] (the raw
          // catalog-listing value, synchronously available) stands in for
          // it — a card play must not block on a network round-trip.
          'poster': mt == 'movie'
              ? posterForMovie(
                  coverUrl: widget.item.extra['cover_url'] ?? '',
                  fanartUrl: widget.item.extra['fanart_url'] ?? '',
                  posterUrl: widget.item.posterUrl,
                )
              : widget.item.posterUrl,
          'mediaType': mt,
        },
      );
    } else {
      // Series / directory — the details page is where you pick an episode.
      _open();
    }
  }

  void _sheet() => _isLive
      ? showDesktopLiveDialog(context, widget.pluginId, widget.item)
      : showDesktopItemDialog(context, widget.pluginId, widget.item);

  @override
  Widget build(BuildContext context) {
    final ratio = widget.landscape
        ? 16 / 9
        // Song and podcast covers are square: 2:3 cut their sides off.
        : isAudioMediaType(widget.item.mediaType)
            ? 1.0
            : 2 / 3;
    final imgW = cacheWidthFor(context, widget.width * 1.1);

    return SizedBox(
      width: widget.width,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: _open,
          onSecondaryTap: _sheet,
          // Touchscreen laptops / tablets that still land on the desktop
          // shell have no right-click: a long press opens the same sheet.
          onLongPress: _sheet,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedScale(
                scale: _hover ? 1.05 : 1.0,
                duration: motionDuration(const Duration(milliseconds: 130)),
                curve: Curves.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: _hover
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.45),
                              blurRadius: 22,
                              offset: const Offset(0, 10),
                            ),
                          ]
                        : null,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: AspectRatio(
                      aspectRatio: ratio,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (widget.item.posterUrl.isNotEmpty)
                            CachedNetworkImage(
                              // Web-only, no-op on every other platform — see image_sizing.dart's
                              // "ImageRenderMethodForWeb.HttpGet" section for why every
                              // CachedNetworkImage call site in the app sets this.
                              imageRenderMethodForWeb:
                                  ImageRenderMethodForWeb.HttpGet,
                              imageUrl: posterSrc(widget.item.posterUrl, imgW,
                                  proxy: true),
                              memCacheWidth: imgW,
                              fit: BoxFit.cover,
                              fadeInDuration: motionDuration(
                                  const Duration(milliseconds: 160)),
                              placeholder: (_, __) =>
                                  const ColoredBox(color: AppTheme.surface2),
                              errorWidget: (_, __, ___) =>
                                  _Fallback(title: widget.item.title),
                            )
                          else
                            _Fallback(title: widget.item.title),
                          // On air / when it starts, as on the phone and TV.
                          if (liveCardPill(widget.item, fontSize: 11)
                              case final pill?)
                            Positioned(top: 6, left: 6, child: pill),
                          Positioned(
                            top: 6,
                            right: 6,
                            child: LanguageBadgePill(
                                lang: widget.item.extra['lang'] ?? '',
                                subs: widget.item.extra['subs'] ?? '',
                                direction: Axis.vertical),
                          ),
                          ...cardBadgeOverlay(catalogItemBadge(widget.item)),
                          AnimatedOpacity(
                            opacity: _hover ? 1 : 0,
                            duration: motionDuration(
                                const Duration(milliseconds: 130)),
                            child: _HoverOverlay(
                              live: _isLive,
                              onPlay: _isLive ? _open : _play,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: widget.captionHeight,
                child: Text.rich(
                  TextSpan(text: widget.item.title, children: [
                    if (isAudioMediaType(widget.item.mediaType))
                      TextSpan(
                          text: '\n${audioCaption(widget.item, kind: true)}',
                          style: const TextStyle(color: AppTheme.textLow)),
                  ]),
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _hover ? AppTheme.textHigh : AppTheme.textMid,
                    fontSize: widget.titleSize,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HoverOverlay extends StatelessWidget {
  final bool live;
  final VoidCallback onPlay;
  const _HoverOverlay({required this.live, required this.onPlay});

  @override
  Widget build(BuildContext context) {
    // A Play pill along the bottom of the poster — clicking the poster
    // itself already opens details, so there's no separate info button.
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black87],
          stops: [0.45, 1.0],
        ),
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: onPlay,
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                decoration: BoxDecoration(
                  color: AppTheme.textHigh.withValues(alpha: 0.95),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                        live ? Icons.sensors_rounded : Icons.play_arrow_rounded,
                        size: 18,
                        color: AppTheme.bg),
                    const SizedBox(width: 4),
                    Text(live ? 'Guarda' : 'Play',
                        style: const TextStyle(
                            color: AppTheme.bg,
                            fontSize: 13,
                            fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Fallback extends StatelessWidget {
  final String title;
  const _Fallback({required this.title});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppTheme.surface2,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
            title,
            maxLines: 3,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppTheme.textLow, fontSize: 12),
          ),
        ),
      ),
    );
  }
}
