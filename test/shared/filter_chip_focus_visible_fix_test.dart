// The chips of Calendario and La mia lista: the chosen one looked the same
// with the focus and without (Android TV emulator, 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/widgets/plugin_filter.dart';

void main() {
  testWidgets('one border only: the focused chip\'s', (tester) async {
    final a = FocusNode(), b = FocusNode();
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Row(children: [
      FilterChipButton(
          u: 1, label: 'Tutti', selected: true, focusNode: a, onTap: () {}),
      FilterChipButton(u: 1, label: 'Film', focusNode: b, onTap: () {}),
    ])));
    double border(String label) => ((tester
                .widget<Container>(find
                    .ancestor(
                        of: find.text(label), matching: find.byType(Container))
                    .first)
                .decoration! as BoxDecoration)
            .border! as Border)
        .top
        .color
        .a;
    a.requestFocus();
    await tester.pumpAndSettle();
    expect([border('Tutti'), border('Film')], [1, 0]);
    b.requestFocus();
    await tester.pumpAndSettle();
    expect([border('Tutti'), border('Film')], [0, 1]);
  });
}
