import 'package:flutter/widgets.dart';

/// The cards of a windowed row built so far: a step builds only the one
/// coming in, the others are the very same widgets, which Flutter skips.
///
/// A card kept here never sees new data by itself: the row must [clear] it
/// whenever its own widget or dependencies change.
class BuiltCards {
  final _cards = <int, Widget>{};
  Object? _size;

  void clear() => _cards.clear();

  /// Drops the cards out of [from]..[to] (excluded), and all of them when
  /// [size], what the cards are measured from, isn't the one they have.
  void keep(int from, int to, {required Object size}) {
    if (_size != size) {
      _size = size;
      _cards.clear();
    }
    _cards.removeWhere((i, _) => i < from || i >= to);
  }

  Widget at(int i, Widget Function() build) => _cards[i] ??= build();
}
