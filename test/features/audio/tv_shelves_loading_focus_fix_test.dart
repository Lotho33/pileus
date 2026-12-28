// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show CatalogItem;
import 'package:pileus/features/audio/presentation/tv/tv_shelves.dart';

/// Down pressed while the music home is still loading (seen on a Mi TV
/// Stick): the next usable row was several rows of grey tiles away, not built
/// yet, and the focus stayed on the card left behind, out of sight.
TvShelf _row(String id, {bool loading = false}) => TvShelf(
    id: id,
    title: 'Riga $id',
    loading: loading,
    items: loading
        ? const []
        : [
            for (var i = 0; i < 3; i++)
              CatalogItem(id: '$id$i', title: '$id-$i', mediaType: 'music')
          ],
    onOpen: (_, __) {});

void main() {
  late FocusNode entry;
  setUp(() => entry = FocusNode());
  tearDown(() => entry.dispose());

  Future<void> show(WidgetTester t, List<TvShelf> rows) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: TvShelves(entry: entry, shelves: rows))));
  }

  // The focused card: its row, and that it can be seen.
  String focusedRow(WidgetTester t, List<String> ids) {
    final at = t.binding.focusManager.primaryFocus!.rect;
    for (final id in ids) {
      final f = find.text('Riga $id');
      if (f.evaluate().isEmpty) continue;
      final title = t.getRect(f);
      if (title.top >= -1 &&
          title.top < 1080 &&
          at.top > title.top &&
          at.top - title.bottom < 60) {
        return id;
      }
    }
    return 'nessuna ($at)';
  }

  testWidgets('down over rows still loading: the cursor lands, in view',
      (t) async {
    final ids = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
    await show(t, [
      _row('a'),
      for (final id in ['b', 'c', 'd', 'e']) _row(id, loading: true),
      for (final id in ['f', 'g', 'h']) _row(id),
    ]);
    await t.pumpAndSettle();
    expect(focusedRow(t, ids), 'a');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    expect(focusedRow(t, ids), 'f');
  });

  testWidgets('empty rows dropped above: the current row stays in place',
      (t) async {
    final ids = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
    await show(t, [
      _row('a'),
      _row('b', loading: true),
      _row('c', loading: true),
      for (final id in ['d', 'e', 'f', 'g', 'h']) _row(id),
    ]);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    final before = t.getRect(find.text('Riga d'));
    await show(t, [_row('a'), for (final id in ids.skip(3)) _row(id)]);
    await t.pump();
    expect(t.getRect(find.text('Riga d')), before);
    await t.pumpAndSettle();
    expect(t.getRect(find.text('Riga d')), before);
    expect(focusedRow(t, ids), 'd');
    // ...and one that arrives above.
    await show(t, [_row('a'), _row('b'), for (final id in ids.skip(3)) _row(id)]);
    await t.pumpAndSettle();
    expect(t.getRect(find.text('Riga d')), before);
    expect(focusedRow(t, ids), 'd');
  });
}
