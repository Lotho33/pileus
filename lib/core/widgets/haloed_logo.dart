import 'dart:ui' as ui;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart' show PictureInfo;
import 'package:flutter_svg/flutter_svg.dart' as svg_lib;

import '../perf_profile.dart';
import '../theme/app_theme.dart';
import 'logo_halo_rule.dart' show RuledHalo;
import 'smart_logo.dart' show LogoHaloKind;

/// A logo and a halo in its own shape (logo_halo_rule.dart), painted together:
/// neither is ever on screen without the other.
///
/// The halo is blurred once and kept as a picture. An ImageFiltered would be
/// blurred again on every frame, the row's scrolling included: Impeller keeps
/// no layer from one frame to the next, RepaintBoundary or not.
/// "Hardware modesto": four copies a step away from the logo, no blur.
class HaloedLogo extends StatefulWidget {
  /// The logo: [image], or the address of an SVG.
  final ImageProvider? image;
  final String svg;
  final RuledHalo halo;
  final Size size;
  final Alignment alignment;
  final Widget fallback;

  const HaloedLogo({
    super.key,
    this.image,
    this.svg = '',
    required this.halo,
    required this.size,
    required this.alignment,
    required this.fallback,
  });

  @override
  State<HaloedLogo> createState() => _HaloedLogoState();
}

class _HaloedLogoState extends State<HaloedLogo> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener((info, _) {
    _show(info.image.clone());
    info.dispose();
  }, onError: (_, __) => _fail());
  ui.Image? _logo;
  // Null under "hardware modesto".
  ui.Image? _blurred;
  bool _failed = false;
  double _dpr = 1;
  // What a load that comes back late was for.
  int _load = 0;

  bool get _modest => _drawnModest ??= lowPowerUi;
  bool? _drawnModest;

  double get _sigma => widget.size.width * 0.017;
  double get _margin => _sigma * 3;
  Color get _color =>
      widget.halo.kind == LogoHaloKind.light ? AppTheme.textHigh : Colors.black;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (_load > 0 && dpr == _dpr) return;
    _dpr = dpr;
    _start();
  }

  @override
  void didUpdateWidget(HaloedLogo old) {
    super.didUpdateWidget(old);
    if (old.image != widget.image ||
        old.svg != widget.svg ||
        old.halo != widget.halo ||
        old.size != widget.size ||
        old.alignment != widget.alignment ||
        _drawnModest != lowPowerUi) {
      _start();
    }
  }

  void _start() {
    final load = ++_load;
    _drawnModest = lowPowerUi;
    _failed = false;
    _stream?.removeListener(_listener);
    _stream = null;
    if (widget.image case final image?) {
      _stream = image.resolve(createLocalImageConfiguration(context))
        ..addListener(_listener);
      return;
    }
    svg_lib.vg.loadPicture(svg_lib.SvgNetworkLoader(widget.svg), context).then(
        (info) {
      if (mounted && load == _load) _show(_fromSvg(info));
      info.picture.dispose();
    }, onError: (Object _) {
      if (load == _load) _fail();
    });
  }

  ui.Image _fromSvg(PictureInfo info) {
    final k =
        applyBoxFit(BoxFit.contain, info.size, widget.size).destination.width /
            info.size.width *
            _dpr;
    final rec = ui.PictureRecorder();
    Canvas(rec)
      ..scale(k)
      ..drawPicture(info.picture);
    return _toImage(rec, info.size * k);
  }

  static ui.Image _toImage(ui.PictureRecorder rec, Size size) {
    final picture = rec.endRecording();
    final image = picture.toImageSync(
        size.width.ceil().clamp(1, 4096), size.height.ceil().clamp(1, 4096));
    picture.dispose();
    return image;
  }

  void _show(ui.Image logo) {
    if (!mounted) return logo.dispose();
    _drop();
    _logo = logo;
    if (!_modest) {
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec)
        ..scale(_dpr)
        ..translate(_margin, _margin)
        ..saveLayer(
            null,
            Paint()
              ..imageFilter =
                  ui.ImageFilter.blur(sigmaX: _sigma, sigmaY: _sigma));
      _paintLogo(canvas, logo, widget.size, widget.alignment, _color);
      canvas.restore();
      _blurred = _toImage(
          rec,
          Size(widget.size.width + _margin * 2,
                  widget.size.height + _margin * 2) *
              _dpr);
    }
    // An image already in memory answers before the first build.
    setState(() {});
  }

  void _fail() {
    if (mounted) setState(() => _failed = true);
  }

  void _drop() {
    _logo?.dispose();
    _blurred?.dispose();
    _logo = _blurred = null;
  }

  @override
  void dispose() {
    _load++;
    _stream?.removeListener(_listener);
    _drop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.fallback;
    final logo = _logo;
    return RepaintBoundary(
      child: CustomPaint(
        size: widget.size,
        painter: logo == null
            ? null
            : _HaloPainter(logo, _blurred, _dpr, _margin, _color,
                0.15 + 0.75 * widget.halo.strength, widget.alignment),
      ),
    );
  }
}

void _paintLogo(Canvas canvas, ui.Image logo, Size size, Alignment alignment,
    [Color? tint]) {
  final src = Size(logo.width.toDouble(), logo.height.toDouble());
  canvas.drawImageRect(
    logo,
    Offset.zero & src,
    alignment.inscribe(
        applyBoxFit(BoxFit.contain, src, size).destination, Offset.zero & size),
    Paint()
      ..filterQuality = FilterQuality.medium
      ..colorFilter =
          tint == null ? null : ColorFilter.mode(tint, BlendMode.srcIn),
  );
}

class _HaloPainter extends CustomPainter {
  final ui.Image logo;
  final ui.Image? blurred;
  final double dpr;
  final double margin;
  final Color color;
  final double opacity;
  final Alignment alignment;
  const _HaloPainter(this.logo, this.blurred, this.dpr, this.margin, this.color,
      this.opacity, this.alignment);

  @override
  void paint(Canvas canvas, Size size) {
    if (blurred case final b?) {
      canvas.drawImageRect(
        b,
        Offset.zero & Size(b.width.toDouble(), b.height.toDouble()),
        Offset(-margin, -margin) &
            Size(b.width.toDouble(), b.height.toDouble()) / dpr,
        Paint()
          ..filterQuality = FilterQuality.low
          ..color = Color.fromRGBO(0, 0, 0, opacity),
      );
    } else {
      // A sharp rim is brighter than a blurred one: the copies are fainter.
      final tint = color.withValues(alpha: opacity * 0.6);
      final d = size.width * 0.004;
      for (final o in [
        Offset(-d, -d),
        Offset(d, -d),
        Offset(-d, d),
        Offset(d, d)
      ]) {
        canvas
          ..save()
          ..translate(o.dx, o.dy);
        _paintLogo(canvas, logo, size, alignment, tint);
        canvas.restore();
      }
    }
    _paintLogo(canvas, logo, size, alignment);
  }

  @override
  bool shouldRepaint(_HaloPainter old) =>
      old.logo != logo ||
      old.blurred != blurred ||
      old.opacity != opacity ||
      old.color != color;
}
