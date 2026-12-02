// mpv's `sub-text` lists every subtitle event active at the playhead. On an
// HLS stream with WebVTT segments, a seek makes mpv demux the segments around
// the new position again and add their cues a second time (they carry no file
// position for its duplicate check), so after a few ±10 s skips the same line
// showed stacked up to the top of the picture (desktop, 01/12/2026).

/// The lines of [text] with repeated cues dropped, order kept.
///
/// A cue repeated whole (A B A B A B) collapses to its first copy (A B); any
/// other repeated line keeps only its first occurrence. A cue is never this
/// long by accident, and two identical lines in one cue ("No!" / "No!") are
/// rarer than the bug.
List<String> dedupeSubtitleLines(Iterable<String> text) {
  final lines = [
    for (final chunk in text)
      for (final l in chunk.split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
  ];
  if (lines.length < 2) return lines;
  // Whole-cue repetition: the shortest period that tiles the list.
  for (var p = 1; p <= lines.length ~/ 2; p++) {
    if (lines.length % p != 0) continue;
    var tiles = true;
    for (var i = p; i < lines.length && tiles; i++) {
      tiles = lines[i] == lines[i - p];
    }
    if (tiles) return lines.sublist(0, p);
  }
  final seen = <String>{};
  return [
    for (final l in lines)
      if (seen.add(l)) l,
  ];
}
