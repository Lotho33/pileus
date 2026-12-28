import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
import 'package:flutter/foundation.dart' show kIsWeb;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/motion.dart';
import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/image_sizing.dart';

final _google = RegExp(r'=w\d+-h\d+[^/]*$');
final _googleSquare = RegExp(r'=s\d+[^/]*$');
final _apple = RegExp(r'/\d+x\d+(bb|cc|sr)?(-\d+)?\.(jpg|png|webp)$');
final _youtube =
    RegExp(r'^(https://i\d?\.ytimg\.com/vi(?:_webp)?/[^/]+/)[^/?]+(\.\w+)');

/// The same picture as large as its host gives it. Lists carry thumbnails:
/// across a whole phone they are a blur. [side]: how large, where the host
/// can choose.
String fullCoverUrl(String url, {int side = 1200}) {
  if (url.contains('googleusercontent.com') || url.contains('ggpht.com')) {
    return url
        .replaceFirst(_google, '=w$side-h$side-l90-rj')
        .replaceFirst(_googleSquare, '=s$side');
  }
  if (url.contains('mzstatic.com')) {
    return url.replaceFirstMapped(_apple, (m) => '/${side}x${side}bb.${m[3]}');
  }
  final yt = _youtube.firstMatch(url);
  if (yt != null) return '${yt[1]}maxresdefault${yt[2]}';
  return url;
}

/// The cover of the full page: the host's own file, not the server's
/// re-compressed thumbnail. That thumbnail, already loaded by the list, shows
/// until the large one is there, and stays if there is none.
class FullCover extends StatelessWidget {
  final String url;
  final double size;
  final double radius;
  final bool podcast;
  const FullCover(this.url,
      {super.key, required this.size, this.radius = 8, this.podcast = false});

  /// A host that sizes its own covers serves them as they are, on a TV too:
  /// through the server they would be compressed a second time. The others may
  /// link originals of several MB, and the web needs the server's CORS.
  static String _source(String url, int px) {
    // A TV's cover is half the size: a quarter to decode.
    final full = fullCoverUrl(url, side: px <= 600 ? 600 : 1200);
    return !kIsWeb && full != url ? full : posterSrc(full, px);
  }

  @override
  Widget build(BuildContext context) {
    final w = cacheWidthFor(context, size);
    final small = cacheWidthFor(context, 160);
    Widget picture(String src, Widget under) => CachedNetworkImage(
          imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
          imageUrl: src,
          memCacheWidth: w,
          fit: BoxFit.cover,
          width: size,
          height: size,
          fadeInDuration: motionDuration(const Duration(milliseconds: 200)),
          fadeOutDuration: Duration.zero,
          placeholder: (_, __) => under,
          errorWidget: (_, __, ___) => under,
        );
    final empty = ColoredBox(
      color: AppTheme.surface2,
      child: Center(
        child: Icon(podcast ? Icons.podcasts_rounded : Icons.music_note_rounded,
            size: size * .42, color: AppTheme.textLow),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.square(
        dimension: size,
        child: url.isEmpty
            ? empty
            : picture(_source(url, w),
                picture(posterSrc(url, small, proxy: true), empty)),
      ),
    );
  }
}

const _noTint = Color(0xFF3A3560);
final _tints = <String, Color>{};

/// The colour a cover is remembered by, dark enough for white text.
Color tintOf(Iterable<Color> pixels) {
  var r = 0.0, g = 0.0, b = 0.0, sum = 0.0;
  for (final p in pixels) {
    final h = HSVColor.fromColor(p);
    // Vivid pixels count most; a grey cover still averages to its grey.
    final w = .02 + h.saturation * h.value;
    r += p.r * w;
    g += p.g * w;
    b += p.b * w;
    sum += w;
  }
  if (sum == 0) return _noTint;
  final hsl = HSLColor.fromColor(
      Color.from(alpha: 1, red: r / sum, green: g / sum, blue: b / sum));
  var tint = hsl
      .withLightness(hsl.lightness.clamp(.22, .36))
      .withSaturation(hsl.saturation.clamp(0, .62));
  // A yellow or a green is far brighter than a blue as light on paper.
  while (tint.toColor().computeLuminance() > .16) {
    tint = tint.withLightness(tint.lightness * .92);
  }
  return tint.toColor();
}

/// Rebuilds [builder] with the tint of [url], fading from the last one.
class CoverTint extends StatefulWidget {
  final String url;
  final Widget Function(BuildContext context, Color tint, Widget? child)
      builder;

  /// What doesn't depend on the tint: not rebuilt at each step of the fade.
  final Widget? child;
  const CoverTint(
      {super.key, required this.url, required this.builder, this.child});

  @override
  State<CoverTint> createState() => _CoverTintState();
}

class _CoverTintState extends State<CoverTint> {
  Color _tint = _noTint;
  ImageStream? _stream;
  ImageStreamListener? _listener;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CoverTint old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _load();
  }

  void _load() {
    _drop();
    final url = widget.url;
    final known = _tints[url];
    if (known != null || url.isEmpty) {
      _tint = known ?? _noTint;
      return;
    }
    final stream = ResizeImage(
            CachedNetworkImageProvider(posterSrc(url, 160, proxy: true),
                imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet),
            width: 24,
            height: 24)
        .resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) async {
      final image = info.image;
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (data == null) return;
        final tint = tintOf([
          for (var i = 0; i + 3 < data.lengthInBytes; i += 4)
            Color.fromARGB(255, data.getUint8(i), data.getUint8(i + 1),
                data.getUint8(i + 2))
        ]);
        if (_tints.length > 200) _tints.remove(_tints.keys.first);
        _tints[url] = tint;
        if (mounted && widget.url == url) setState(() => _tint = tint);
      } catch (_) {
      } finally {
        info.dispose();
      }
    }, onError: (_, __) {});
    stream.addListener(listener);
    _stream = stream;
    _listener = listener;
  }

  void _drop() {
    if (_listener != null) _stream?.removeListener(_listener!);
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: _tint),
        duration: AppScale.motion(const Duration(milliseconds: 450)),
        builder: (context, c, child) =>
            widget.builder(context, c ?? _tint, child),
        // Its own layer: the fade repaints the colour behind, not the page.
        child:
            widget.child == null ? null : RepaintBoundary(child: widget.child),
      );
}
