// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/media/presentation/widgets/details_common.dart';

/// `ScrollEdgeFade._edges()` interroga `controller.position.maxScrollExtent`
/// appena `controller.hasClients` è true, ma la `ScrollPosition` del figlio
/// `SingleChildScrollView` si aggancia durante la *build* (initState di
/// `Scrollable`) e le sue content dimensions arrivano solo al layout: in
/// quella prima passata `ScrollMetrics.maxScrollExtent` è `_maxScrollExtent!`
/// e la lettura lancia `_TypeError: Null check operator used on a null value`.
/// Accade a ogni apertura di Dettagli / Episodio (entrambi passano
/// `fadeColor`, quindi il path `_strips` dove lo scroll view è *fratello*
/// dell'AnimatedBuilder e si monta prima di esso): il builder che throw fa
/// cadere lo strato fade in `ErrorWidget` sopra il contenuto scrollabile.
void main() {
  Widget harness(ScrollController controller) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              height: 300,
              child: ScrollEdgeFade(
                controller: controller,
                fadeColor: const Color(0xFF0E0E1A),
                child: SingleChildScrollView(
                  controller: controller,
                  child: const SizedBox(height: 1200),
                ),
              ),
            ),
          ),
        ),
      );

  int strips(WidgetTester tester) => tester
      .widgetList<DecoratedBox>(find.descendant(
          of: find.byType(ScrollEdgeFade), matching: find.byType(DecoratedBox)))
      .where((w) => (w.decoration as BoxDecoration?)?.gradient != null)
      .length;

  testWidgets('ScrollEdgeFade does not throw on the first layout pass',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(harness(controller));

    // Prima passata: il figlio si è agganciato al controller ma non ha
    // ancora le content dimensions. Nessun exception è tollerato qui.
    expect(tester.takeException(), isNull,
        reason: 'ScrollEdgeFade ha lanciato al primo layout');

    // Il fade resta funzionale: a metà lista entrambi i bordi hanno
    // contenuto oltre.
    controller.jumpTo(300);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(strips(tester), 2);

    // A fine lista il bordo basso non ha più niente da sfumare.
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(strips(tester), 1);
  });
}
