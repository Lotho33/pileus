// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/media/presentation/widgets/details_info_dialog.dart';

void main() {
  test('infoFacts drops empty values and maps the status', () {
    final f = infoFacts(
        cast: ['A', ' ', 'B'], genres: const [], status: 'RELEASING', year: 0);
    expect(f.map((x) => '${x.label}=${x.value}'),
        ['Cast=A, B', 'Stato=In corso']);
  });

  testWidgets('the chip opens the whole plot and cast; OK closes it',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: TvInfoChip(
            title: 'Odissea',
            plot: 'Una lunga trama.',
            facts: infoFacts(cast: ['Matt Damon', 'Tom Holland'], directors: ['Nolan']),
            focusNode: FocusNode()..requestFocus(),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('Trama e cast'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Una lunga trama.'), findsOneWidget);
    expect(find.text('Matt Damon, Tom Holland'), findsOneWidget);
    expect(find.text('REGIA'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Una lunga trama.'), findsNothing);
  });
}
