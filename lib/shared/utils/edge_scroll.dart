/// First card in view of a TV row after focus moved to [focused] — the same
/// rule as pileus-vega's CarouselRow (and Android TV / Prime Video): focus
/// moves across the cards on screen, and the row only slides when focus
/// gets within one card of an edge, so a card past the focused one always
/// shows. Most presses move only the highlight, not the whole row — on a
/// weak box much less to repaint than sliding the row on every press.
///
/// [first]: the first card in view before the move. [visible]: whole cards
/// that fit. [count]: cards in the row (load-more card included).
int edgeScrollFirst({
  required int first,
  required int focused,
  required int visible,
  required int count,
}) {
  if (visible <= 0 || count <= visible) return 0;
  // One card of margin, if the row shows enough cards to keep one each side.
  final margin = ((visible - 1) ~/ 2).clamp(0, 1);
  var next = first;
  if (focused < next + margin) {
    next = focused - margin;
  } else if (focused > next + visible - 1 - margin) {
    next = focused - visible + 1 + margin;
  }
  return next.clamp(0, count - visible);
}
