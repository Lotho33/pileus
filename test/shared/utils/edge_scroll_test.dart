import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/utils/edge_scroll.dart';

/// Focus moves across the cards on screen; the row slides only near an edge.
void main() {
  int walk(List<int> focus, {int visible = 7, int count = 20}) {
    var first = 0;
    for (final f in focus) {
      first = edgeScrollFirst(
          first: first, focused: f, visible: visible, count: count);
    }
    return first;
  }

  test('right: the row stays until the second-to-last card in view', () {
    expect(walk([1, 2, 3, 4, 5]), 0);
    expect(walk([1, 2, 3, 4, 5, 6]), 1);
    expect(walk([1, 2, 3, 4, 5, 6, 7]), 2);
  });

  test('left: the row stays until the second card in view', () {
    final there = [for (var i = 1; i <= 10; i++) i]; // first = 5
    expect(walk(there), 5);
    expect(walk([...there, 9, 8, 7]), 5);
    expect(walk([...there, 9, 8, 7, 6, 5]), 4);
    expect(walk([...there, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0]), 0);
  });

  test('the row end: the last card reaches the last slot', () {
    expect(walk([for (var i = 1; i < 20; i++) i]), 13);
  });

  test('a row that fits never slides', () {
    expect(walk([1, 2, 3, 4], count: 5), 0);
  });

  test('back to the start in one jump', () {
    expect(walk([...List.generate(15, (i) => i + 1), 0]), 0);
  });
}
