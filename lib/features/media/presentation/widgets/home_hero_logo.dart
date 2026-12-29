// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../../core/grpc/clients/media_client.dart';
import '../../../../core/perf_profile.dart';
import '../../../../core/widgets/logo_halo_rule.dart';
import '../../../../core/widgets/smart_logo.dart';
import 'home_hero_background.dart';

/// The TV home's black gradient over the left [kHomeShadeWidth] of the screen.
const kHomeShadeWidth = 0.6;
const kHomeShade = LinearGradient(
  begin: Alignment.centerLeft,
  end: Alignment.centerRight,
  stops: [0.0, 0.504, 0.917, 1.0],
  colors: [
    Color(0xEE000000),
    Color(0xAA000000),
    Color(0x0E000000),
    Colors.transparent
  ],
);

/// Flat background of the "hardware modesto" hero. A touch lighter than
/// AppTheme.bg (0xFF0D0D1A) — that read too near-black, and a black-lettered
/// logo needs some contrast.
const kHomeModestBg = Color(0xFF181528);

/// Opacity of [kHomeShade] at [x], a share of the screen's width.
double homeShadeAt(double x) {
  final stops = kHomeShade.stops!, colors = kHomeShade.colors;
  final t = x / kHomeShadeWidth;
  if (t <= 0) return colors.first.a;
  for (var i = 1; i < stops.length; i++) {
    if (t <= stops[i]) {
      final k = (t - stops[i - 1]) / (stops[i] - stops[i - 1]);
      return colors[i - 1].a + (colors[i].a - colors[i - 1].a) * k;
    }
  }
  return 0;
}

/// The logo of the TV home's hero (not a live's), with the halo its background
/// calls for. Decided when the logo comes on screen and kept until it leaves: a
/// measurement that lands meanwhile counts the next time.
class HomeHeroLogo extends StatefulWidget {
  final CatalogItem item;
  final double maxWidth;
  final double maxHeight;

  /// The catalog shows no pictures (CatalogDef.disableHeroBackground).
  final bool noPicture;
  final Widget fallback;

  @visibleForTesting
  final Widget Function(Color? tint)? debugImage;

  const HomeHeroLogo({
    super.key,
    required this.item,
    required this.maxWidth,
    required this.maxHeight,
    required this.fallback,
    this.noPicture = false,
    this.debugImage,
  });

  @override
  State<HomeHeroLogo> createState() => _HomeHeroLogoState();
}

class _HomeHeroLogoState extends State<HomeHeroLogo> {
  LogoMeta? _meta;
  RuledHalo? _halo;
  bool _decided = false;
  bool _modest = false;

  @override
  void didUpdateWidget(HomeHeroLogo old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id ||
        old.item.logoUrl != widget.item.logoUrl) {
      _decided = false;
    }
  }

  void _decide(double screenW) {
    if (_decided && _modest == lowPowerUi) return;
    // The first frame of the app can come before the screen has a size.
    if (screenW <= 0 || widget.maxWidth <= 0) return;
    _decided = true;
    _modest = lowPowerUi;
    final item = widget.item;
    final meta = _meta = item.hasLogoMeta() ? item.logoMeta : null;
    _halo = null;
    if (meta == null || !hasHaloEdges(meta)) return;
    final flat = _modest
        ? kHomeModestBg.computeLuminance()
        : widget.noPicture || homeHeroImageUrl(item).isEmpty
            ? underShade(kHomeHeroFlat.computeLuminance(), homeShadeAt(0.1))
            : null;
    final Behind? same = flat == null ? null : (mean: flat, high: flat);
    final size = logoDisplaySize(item.logoUrl, meta,
        maxWidth: widget.maxWidth, maxHeight: widget.maxHeight);
    _halo = haloOver(
      meta,
      same != null
          ? [same, same, same]
          : behindLogo(meta, width: size.w / screenW, opacity: homeShadeAt),
    );
  }

  @override
  Widget build(BuildContext context) {
    _decide(MediaQuery.sizeOf(context).width);
    return SmartLogo(
      url: widget.item.logoUrl,
      meta: _meta,
      halo: _halo,
      maxWidth: widget.maxWidth,
      maxHeight: widget.maxHeight,
      alignment: Alignment.centerLeft,
      fallback: widget.fallback,
      debugImage: widget.debugImage,
    );
  }
}
