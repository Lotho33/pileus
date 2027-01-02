// Scala frazionaria (Linux, X11): l'app lavora con una densità 1,2 volte più
// alta. Le coordinate della finestra arrivano dal motore, come dal vero.
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/smooth_wheel.dart';
import 'package:pileus/core/ui_scale.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding
    with UiScale, SmoothWheel {
  @override
  double get uiScale => 1.2;
}

void main() {
  _Binding();

  Future<void> show(WidgetTester t, Widget home) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1536, 864);
    addTearDown(t.view.reset);
    await t.pumpWidget(UiScaleMedia(
        scale: 1.2, child: MaterialApp(home: Scaffold(body: home))));
  }

  // Un evento del motore nel punto [at] della pagina.
  void send(WidgetTester t, ui.PointerChange change, Offset at,
          {double wheel = 0, double moved = 0}) =>
      t.platformDispatcher.onPointerDataPacket!(ui.PointerDataPacket(data: [
        ui.PointerData(
            viewId: t.view.viewId,
            change: change,
            kind: ui.PointerDeviceKind.mouse,
            signalKind: wheel == 0
                ? ui.PointerSignalKind.none
                : ui.PointerSignalKind.scroll,
            physicalX: at.dx * 1.2,
            physicalY: at.dy * 1.2,
            physicalDeltaY: moved * 1.2,
            scrollDeltaY: wheel,
            buttons: change == ui.PointerChange.down ||
                    change == ui.PointerChange.move
                ? kPrimaryButton
                : 0)
      ]));

  testWidgets('misure: la pagina è 1280x720 a 1,2 pixel per punto', (t) async {
    late MediaQueryData mq;
    await show(t, Builder(builder: (c) {
      mq = MediaQuery.of(c);
      return const SizedBox.expand(key: Key('pagina'));
    }));
    expect(mq.size.width, moreOrLessEquals(1280));
    expect(mq.size.height, moreOrLessEquals(720));
    expect(mq.devicePixelRatio, 1.2);
    expect(t.getSize(find.byKey(const Key('pagina'))).width,
        moreOrLessEquals(1280));
  });

  testWidgets('clic e menu cadono al posto giusto', (t) async {
    var taps = 0;
    String? chosen;
    await show(
        t,
        Align(
            alignment: Alignment.bottomRight,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                  width: 40,
                  height: 40,
                  child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => taps++,
                      child: const Text('tocca'))),
              PopupMenuButton<String>(
                  onSelected: (v) => chosen = v,
                  itemBuilder: (_) =>
                      const [PopupMenuItem(value: 'a', child: Text('voce'))],
                  child: const Text('menu')),
            ])));
    Future<void> click(Finder f) async {
      final at = t.getCenter(f);
      send(t, ui.PointerChange.add, at);
      send(t, ui.PointerChange.down, at);
      send(t, ui.PointerChange.up, at);
      send(t, ui.PointerChange.remove, at);
      await t.pumpAndSettle();
    }

    await click(find.text('tocca'));
    expect(taps, 1);
    await click(find.text('menu'));
    final page = Offset.zero & const Size(1280, 720);
    expect(page.contains(t.getBottomRight(find.text('voce'))), isTrue);
    await click(find.text('voce'));
    expect(chosen, 'a');
  });

  testWidgets('la riga trascinata sta sotto il cursore', (t) async {
    final rows = ['a', 'b', 'c', 'd', 'e'];
    await show(
        t,
        StatefulBuilder(
            builder: (_, set) => ReorderableListView(
                    buildDefaultDragHandles: false,
                    onReorderItem: (from, to) =>
                        set(() => rows.insert(to, rows.removeAt(from))),
                    children: [
                      for (final (i, r) in rows.indexed)
                        ReorderableDragStartListener(
                            key: ValueKey(r),
                            index: i,
                            child: SizedBox(height: 100, child: Text(r)))
                    ])));
    final from = t.getTopLeft(find.text('d')) + const Offset(5, 5);
    send(t, ui.PointerChange.add, from);
    send(t, ui.PointerChange.down, from);
    await t.pump();
    for (var i = 1; i <= 9; i++) {
      send(t, ui.PointerChange.move, from + Offset(0, -20.0 * i), moved: -20);
      await t.pump(const Duration(milliseconds: 16));
    }
    final at = from + const Offset(0, -180);
    final row = t.getTopLeft(find.text('d'));
    expect((row + const Offset(5, 5) - at).distance, lessThan(25),
        reason: 'riga $row, cursore $at');
    send(t, ui.PointerChange.up, at);
    await t.pumpAndSettle();
    expect(rows.indexOf('d'), 1, reason: '$rows');
  });

  testWidgets('uno scatto di rotella vale quanto a scala 1', (t) async {
    final list = ScrollController();
    addTearDown(list.dispose);
    await show(
        t,
        ListView.builder(
            controller: list,
            itemExtent: 100,
            itemCount: 50,
            itemBuilder: (_, i) => Text('$i')));
    send(t, ui.PointerChange.add, const Offset(300, 300));
    send(t, ui.PointerChange.hover, const Offset(300, 300), wheel: 53);
    await t.pumpAndSettle();
    expect(list.offset, moreOrLessEquals(53));
  });

  test('PILEUS_SCALE: valori senza senso = 1', () {
    expect(parseUiScale('1.2'), 1.2);
    for (final v in [null, '', 'x', '0', '-1', '9', 'NaN']) {
      expect(parseUiScale(v), 1, reason: '$v');
    }
  });
}
