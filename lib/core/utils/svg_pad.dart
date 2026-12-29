/// [svg] with some air around the drawing, [pad] of its side on each: some
/// plugins' logos reach the very edge of their viewBox (a line's round end
/// even past it), and the picture's box shaved them there. Left alone when
/// its box can't be read.
String padSvg(String svg, double pad) {
  final tag = RegExp(r'<svg\b[^>]*>', caseSensitive: false).firstMatch(svg);
  if (tag == null) return svg;
  final root = tag[0]!;
  String attr(String name) =>
      RegExp('\\s$name\\s*=\\s*["\']([^"\']*)["\']', caseSensitive: false)
          .firstMatch(root)?[1] ??
      '';
  double? size(String name) =>
      double.tryParse(attr(name).replaceFirst(RegExp(r'px$'), ''));
  final given = attr('viewBox');
  final box = given.isNotEmpty
      ? [
          for (final n in given.trim().split(RegExp(r'[\s,]+')))
            double.tryParse(n)
        ]
      : [0.0, 0.0, size('width'), size('height')];
  if (box.length != 4 || box.contains(null)) return svg;
  final [x!, y!, w!, h!] = box;
  if (w <= 0 || h <= 0) return svg;
  final d = (w > h ? w : h) * pad;
  final wider = 'viewBox="${x - d} ${y - d} ${w + 2 * d} ${h + 2 * d}"';
  final out = given.isNotEmpty
      ? root.replaceFirst(
          RegExp('viewBox\\s*=\\s*["\'][^"\']*["\']', caseSensitive: false),
          wider)
      : root.replaceFirst(
          RegExp(r'<svg\b', caseSensitive: false), '<svg $wider');
  return svg.replaceRange(tag.start, tag.end, out);
}
