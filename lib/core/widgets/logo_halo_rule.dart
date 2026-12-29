import 'dart:math' as math;

import '../grpc/clients/media_client.dart' show LogoMeta;
import 'smart_logo.dart' show LogoHaloKind;

// Which halo a logo needs over the picture that is really behind it: a port of
// mycelium's internal/logometa/halo.go (docs/pileus-contract.md, "Halo rule").
// test/core/widgets/halo_cases.json are its cases: they change together.

/// Luminance behind a third of the logo, the client's gradient included:
/// average and bright spots.
typedef Behind = ({double mean, double high});

typedef RuledHalo = ({LogoHaloKind kind, double strength});

const RuledHalo kNoHalo = (kind: LogoHaloKind.none, strength: 0);

/// Left edge and width of the measured box, in shares of the screen.
const _boxLeft = 0.0292, _boxWidth = 0.273;

bool hasHaloEdges(LogoMeta? m) => m != null && m.edges.length == 3;

RuledHalo haloOver(LogoMeta m, List<Behind> behind) {
  if (!hasHaloEdges(m) || m.coverage >= 0.97) return kNoHalo;
  double lost(double lum, double b) {
    final c = (math.max(lum, b) + 0.05) / (math.min(lum, b) + 0.05);
    return (2.5 - c).clamp(0.0, 1.0);
  }

  var strength = 0.0, missing = 0.0, dark = 0.0;
  for (var i = 0; i < 3; i++) {
    final e = m.edges[i];
    // 0.08, which a 32-bit float holds as a hair less.
    if (e.share < 0.0799999) continue;
    var part = 0.0;
    for (final (lum, weight) in [
      (e.lumLow, 0.25),
      (e.lumMid, 0.5),
      (e.lumHigh, 0.25),
    ]) {
      final l = (lost(lum, behind[i].mean) + lost(lum, behind[i].high)) /
          2 *
          weight *
          (1 - e.outline);
      part += l;
      missing += l * e.share;
      if (lum < 0.075) dark += l * e.share;
    }
    // The worst third decides: a word that vanishes at its end is not read.
    strength = math.max(strength, part);
  }
  if (strength < 0.20) return kNoHalo;
  strength = (strength * 100).round() / 100;
  if (dark < 0.6 * missing) {
    return (kind: LogoHaloKind.dark, strength: strength);
  }
  // A bright rim around a coloured word is the first thing seen: kept faint.
  final rgb = [m.color >> 16 & 0xff, m.color >> 8 & 0xff, m.color & 0xff];
  if (rgb.reduce(math.max) - rgb.reduce(math.min) >= 64) {
    strength = math.min(strength, 0.25);
  }
  return (kind: LogoHaloKind.light, strength: strength);
}

/// What each third of a logo [width] wide (share of the screen) is drawn over.
/// [opacity] is the black gradient at a horizontal position of the screen.
/// Without a measurement nothing is known of the picture: half of it counts as
/// black, half as white.
List<Behind> behindLogo(
  LogoMeta m, {
  required double width,
  required double Function(double x) opacity,
}) {
  final known = m.backdropMean.length == 6 && m.backdropHigh.length == 6;
  return [
    for (var i = 0; i < 3; i++)
      () {
        final x = _boxLeft + width * (i + 0.5) / 3;
        var mean = 0.0, high = 1.0;
        if (known) {
          final c = math.min(2, ((x - _boxLeft) / _boxWidth * 3).floor());
          mean = (m.backdropMean[c] + m.backdropMean[c + 3]) / 2;
          high = math.max(m.backdropHigh[c], m.backdropHigh[c + 3]);
        }
        final a = opacity(x);
        return (mean: underShade(mean, a), high: underShade(high, a));
      }(),
  ];
}

/// The luminance [lum] under a black gradient of [opacity], which mixes sRGB
/// values and not light.
double underShade(double lum, double opacity) {
  var v =
      lum > 0.0031308 ? 1.055 * math.pow(lum, 1 / 2.4) - 0.055 : lum * 12.92;
  v *= 1 - opacity;
  return v <= 0.04045
      ? v / 12.92
      : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
}
