import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/theme/app_theme.dart';
import '../../core/utils/image_sizing.dart';
import '../../core/utils/media_type.dart' show isAudioMediaType;
import '../../core/widgets/smart_logo.dart';
import '../../features/media/data/media_repository.dart';
import '../../features/media/my_list.dart';
import '../../features/player/episode_poster.dart';
import '../../features/player/resolve_and_play.dart';
import '../../shared/responsive.dart';
import '../../shared/widgets/open_catalog_item.dart';
import '../../shared/widgets/meta_line.dart';
import 'bleed_backdrop.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

/// Large-screen hero: the first item of the active plugin's first non-live
/// catalog, shown as a wide backdrop with a left-aligned logo / metadata and
/// Play + Info actions. Static (no cycling) — same choice as the mobile hero.
class DesktopHero extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;
  final double height;
  final Breakpoint bp;

  /// The computer app: a rounded box as wide as the rows, with "La mia lista"
  /// too.
  final bool app;

  const DesktopHero({
    super.key,
    required this.pluginId,
    required this.item,
    required this.height,
    required this.bp,
    this.app = false,
  });

  /// Around the box, and the left edge of the rows under it.
  static const appMargin = 24.0;

  /// The box while its title is on the way.
  static Widget placeholder(double height) =>
      _box(height, const ColoredBox(color: AppTheme.surface));

  static Widget _box(double height, Widget child) => Container(
        height: height,
        margin: const EdgeInsets.symmetric(horizontal: appMargin),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
            color: AppTheme.surface, borderRadius: BorderRadius.circular(18)),
        child: child,
      );

  @override
  State<DesktopHero> createState() => _DesktopHeroState();
}

// AutomaticKeepAliveClientMixin: the outer page (desktop_home_screen.dart)
// is a plain ListView, whose default ~250px cacheExtent is nowhere near
// this widget's own height (440-760px) — scroll down even a few carousel
// rows and the hero goes far enough outside that window that Flutter fully
// deactivates its Element, not just keeps it offscreen. Scrolling back then
// rebuilds it from scratch: a fresh initState()/_enrich() (an unexpected
// extra GetDetails call — reported that's what surfaced this)
// and a brand new CachedNetworkImage decode for the backdrop/logo racing
// against whatever GPU resource the just-torn-down instance was still
// holding — the far more likely trigger for the CanvasKit
// "texImage2D: no image" black-poster bug than the raster-cache theory
// originally chased for it. Opting into keep-alive here holds this one
// (single, not-per-item) widget's Element alive across any scroll distance,
// the same way the rest of the page's carousels are already fine with their
// own — much cheaper — dispose/recreate cycle.
class _DesktopHeroState extends State<DesktopHero>
    with AutomaticKeepAliveClientMixin {
  final _repo = getIt<MediaRepository>();
  List<String> _genres = const [];
  String _logoUrl = '';
  LogoMeta? _logoMeta;
  String _backdrop = '';
  String _plot = '';
  bool _enriched = false;
  DetailsResponse? _details;
  int _enrichSeq = 0; // guards against a stale getDetails writing back

  @override
  void initState() {
    super.initState();
    _reset();
    _enrich();
  }

  @override
  void didUpdateWidget(DesktopHero old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      _reset();
      _enrich();
    } else if (widget.item.hasLogoMeta() && widget.item.logoUrl == _logoUrl) {
      // The row was re-read with the logo measured (same title, new data).
      _logoMeta = widget.item.logoMeta;
    }
  }

  void _reset() {
    _genres = const [];
    _plot = '';
    _enriched = false;
    _details = null;
    _logoUrl = widget.item.logoUrl;
    _logoMeta = widget.item.logoMeta;
    final ex = widget.item.extra;
    _backdrop = (ex['fanart_url']?.isNotEmpty ?? false)
        ? ex['fanart_url']!
        : (ex['catalog_bg_url']?.isNotEmpty ?? false)
            ? ex['catalog_bg_url']!
            : widget.item.bannerUrl;
  }

  /// Some plugins have no wide art at all: the poster then, as on the TV
  /// (homeHeroImageUrl). Only once the details have said so too, not to show
  /// it for a moment before the real one. Never a team logo or a square cover.
  String get _posterArt {
    final it = widget.item;
    return _enriched &&
            _backdrop.isEmpty &&
            it.mediaType != 'live' &&
            (it.extra['sport_cat'] ?? '').isEmpty &&
            !isAudioMediaType(it.mediaType)
        ? it.posterUrl
        : '';
  }

  Future<void> _enrich() async {
    final seq = ++_enrichSeq;
    try {
      final d = await _repo.getDetails(widget.pluginId, widget.item.id);
      if (!mounted || seq != _enrichSeq) return;
      List<String> genres = const [];
      String logo = _logoUrl;
      LogoMeta? logoMeta = _logoMeta;
      String fanart = '';
      String plot = '';
      if (d.hasSeries()) {
        genres = d.series.genres;
        if (logo.isEmpty) logo = d.series.logoUrl;
        if (logo == d.series.logoUrl && d.series.hasLogoMeta()) {
          logoMeta = d.series.logoMeta;
        }
        fanart = d.series.fanartUrl;
        plot = d.series.plot;
      } else if (d.hasMovie()) {
        genres = d.movie.genres;
        if (logo.isEmpty) logo = d.movie.logoUrl;
        if (logo == d.movie.logoUrl && d.movie.hasLogoMeta()) {
          logoMeta = d.movie.logoMeta;
        }
        fanart = d.movie.fanartUrl;
        plot = d.movie.plot;
      }
      setState(() {
        _details = d;
        _genres = genres;
        _logoUrl = logo;
        _logoMeta = logoMeta;
        _plot = plot;
        _enriched = true;
        if (_backdrop.isEmpty && fanart.isNotEmpty) _backdrop = fanart;
      });
    } catch (_) {
      if (mounted && seq == _enrichSeq) setState(() => _enriched = true);
    }
  }

  void _info() => openCatalogItem(context, widget.pluginId, widget.item);

  void _play() {
    final mt = widget.item.mediaType;
    if (mt == 'movie' || mt == 'episode') {
      resolveAndPlay(
        context,
        widget.pluginId,
        widget.item.id,
        extra: {
          'title': widget.item.title,
          // For a movie, the CW poster must be the horizontal
          // extra['cover_url'] when the plugin has one, never the plain
          // backdrop/vertical poster (_backdrop, already resolved
          // synchronously in _reset(), stands in for "fanart" here — see
          // posterForMovie()). An episode keeps its own thumbnail as-is,
          // same as every other launch site.
          'poster': mt == 'movie'
              ? posterForMovie(
                  coverUrl: widget.item.extra['cover_url'] ?? '',
                  fanartUrl: _backdrop,
                  posterUrl: widget.item.posterUrl,
                )
              : widget.item.posterUrl,
          'mediaType': mt,
        },
      );
    } else {
      _info();
    }
  }

  Widget _secondary(VoidCallback onTap, IconData icon, String label) {
    final big = widget.bp.atLeastLarge;
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: AppTheme.textHigh,
        side: const BorderSide(color: Colors.white24),
        padding: EdgeInsets.symmetric(
            horizontal: big ? 28 : 22, vertical: big ? 20 : 16),
        textStyle: TextStyle(
            fontFamily: AppTheme.buttonFont,
            fontSize: big ? 16 : 15,
            fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _myList() => ListenableBuilder(
        listenable: MyList.instance,
        builder: (context, _) {
          final list = MyList.instance;
          if (!list.supported) return const SizedBox.shrink();
          final saved = list.contains(widget.pluginId, widget.item.id);
          return _secondary(
              () => toggleMyListWithFeedback(
                  ScaffoldMessenger.of(context),
                  MyList.itemFromDetails(widget.pluginId, widget.item, _details,
                      mediaType: widget.item.mediaType)),
              saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
              'La mia lista');
        },
      );

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context); // AutomaticKeepAliveClientMixin contract
    final it = widget.item;
    final imgW = backdropCacheWidth(context);
    final big = widget.bp.atLeastLarge;
    // Same left inset as the catalog rows below (bp.gutter) so the hero copy
    // and the carousels share one left edge.
    final app = widget.app;
    final pad = app ? 36.0 : widget.bp.gutter;
    // The box doesn't grow with its words: a low one has fewer.
    final low = app && widget.height < 400;
    final maxW = big ? 760.0 : 620.0;
    final logoH = low
        ? 96.0
        : big
            ? 168.0
            : 132.0;
    final logoW = big ? 560.0 : 460.0;
    final meta = <String>[
      if (it.rating > 0) '★ ${it.rating.toStringAsFixed(1)}',
      if (it.year > 0) '${it.year}',
      ..._genres.take(3),
    ].join('   ·   ');

    final poster = _posterArt;
    final art = poster.isNotEmpty
        ? posterSrc(poster, imgW, proxy: true)
        : backdropSrc(_backdrop, imgW, proxy: true);
    // Whole pixels: on a fraction the edge row lets some of the picture
    // through its scrim, a thin light line under a bright one.
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final artH = app
        ? widget.height
        : (bleedArtHeight(widget.height, MediaQuery.sizeOf(context).width) *
                    dpr)
                .floorToDouble() /
            dpr;

    final content = Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: artH,
          child: Stack(fit: StackFit.expand, children: [
            if (art.isNotEmpty)
              CachedNetworkImage(
                // Web-only, no-op on every other platform — see image_sizing.dart's
                // "ImageRenderMethodForWeb.HttpGet" section for why every
                // CachedNetworkImage call site in the app sets this.
                imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
                imageUrl: art,
                memCacheWidth: imgW,
                fit: BoxFit.cover,
                alignment: const Alignment(0.2, -0.2),
                placeholder: (_, __) =>
                    const ColoredBox(color: AppTheme.surface),
                errorWidget: (_, __, ___) =>
                    const ColoredBox(color: AppTheme.surface),
              )
            else
              const ColoredBox(color: AppTheme.surface),
            // Left + bottom scrim so the copy sits on solid ground and the art
            // melts into the page below.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  stops: [0.0, 0.55, 1.0],
                  colors: [
                    Color(0xF20D0D1A),
                    Color(0x660D0D1A),
                    Color(0x000D0D1A),
                  ],
                ),
              ),
            ),
            if (!app)
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    stops: [0.0, 0.45],
                    colors: [AppTheme.bg, Colors.transparent],
                  ),
                ),
              ),
          ]),
        ),
        Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                pad,
                0,
                pad,
                app
                    ? 30
                    : big
                        ? 56
                        : 44),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxW),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_logoUrl.isNotEmpty)
                    SmartLogo(
                      url: _logoUrl,
                      meta: _logoMeta,
                      maxWidth: logoW,
                      maxHeight: logoH,
                      fallback:
                          _TitleText(it.title, size: widget.bp.heroTitleSize),
                    )
                  else if (_enriched)
                    _TitleText(it.title, size: widget.bp.heroTitleSize),
                  if (meta.isNotEmpty) ...[
                    SizedBox(height: big ? 18 : 14),
                    MetaLine(
                      meta,
                      style: TextStyle(
                        color: AppTheme.textMid,
                        fontSize: big ? 16 : 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (_plot.isNotEmpty) ...[
                    SizedBox(height: big ? 14 : 12),
                    Text(
                      _plot,
                      maxLines: low ? 2 : 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textMid,
                        fontSize: big ? 15 : 13.5,
                        height: 1.4,
                      ),
                    ),
                  ],
                  SizedBox(height: big ? 28 : 22),
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        onPressed: _play,
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('Riproduci'),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.textHigh,
                          foregroundColor: AppTheme.bg,
                          padding: EdgeInsets.symmetric(
                              horizontal: big ? 32 : 26,
                              vertical: big ? 20 : 16),
                          textStyle: TextStyle(
                              fontFamily: AppTheme.buttonFont,
                              fontSize: big ? 16 : 15,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                      _secondary(
                          _info, Icons.info_outline_rounded, 'Altre info'),
                      if (app) _myList(),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    return app
        ? DesktopHero._box(widget.height, content)
        : SizedBox(
            height: widget.height, width: double.infinity, child: content);
  }
}

class _TitleText extends StatelessWidget {
  final String title;
  final double size;
  const _TitleText(this.title, {this.size = 40});

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: AppTheme.textHigh,
        fontSize: size,
        fontWeight: FontWeight.w800,
        height: 1.05,
      ),
    );
  }
}
