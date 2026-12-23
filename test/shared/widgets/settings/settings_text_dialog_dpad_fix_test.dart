// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/shared/widgets/settings/settings_text_dialog.dart';

/// The FocusNode owned by the nearest enclosing [Focus] of the widget that
/// renders [label] — how a test names "which control has focus" without the
/// dialog handing its nodes out.
FocusNode? _focusNodeOfText(WidgetTester tester, String label) =>
    Focus.of(tester.element(find.text(label)));

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'AUDIT settings text dialog: Giù from the last keyboard row reaches '
      '"Annulla" and OK activates it', (tester) async {
    String? result;
    bool popped = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showSettingsTextInputDialog(
                context,
                title: 'Rinomina profilo',
                initialValue: 'Luca',
              );
              popped = true;
            },
            child: const Text('apri'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle();
    await tester.pump(); // the dialog's post-frame focus on the first key

    expect(find.text('Salva'), findsOneWidget);
    // Landing spot: first key of the top row.
    expect(FocusManager.instance.primaryFocus, _focusNodeOfText(tester, 'a'));

    // Five Giù walk the six rows down to "Spazio" (the last one).
    for (var i = 0; i < 5; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(
        FocusManager.instance.primaryFocus, _focusNodeOfText(tester, 'Spazio'));

    // The Giù that leaves the keyboard must hand focus to the dialog's own
    // buttons, not swallow the event where nothing moves.
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(
        FocusManager.instance.primaryFocus, _focusNodeOfText(tester, 'Annulla'),
        reason: 'the action buttons must be reachable with the D-pad');

    await _press(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Salva'), findsNothing,
        reason: 'OK on the reached button must activate it');
    expect(popped, isTrue);
    expect(result, isNull, reason: 'reached button was "Annulla"');
  });

  testWidgets(
      'AUDIT settings text dialog: "Salva" is reachable from the keyboard '
      'and saves the typed value', (tester) async {
    String? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showSettingsTextInputDialog(
                context,
                title: 'Rinomina profilo',
                initialValue: 'Mario',
              );
            },
            child: const Text('apri'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle();
    await tester.pump();

    for (var i = 0; i < 6; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(FocusManager.instance.primaryFocus,
        _focusNodeOfText(tester, 'Annulla'));

    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(
        FocusManager.instance.primaryFocus, _focusNodeOfText(tester, 'Salva'),
        reason: 'the two dialog buttons must be reachable from each other');

    await _press(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(result, 'Mario');
  });
}
