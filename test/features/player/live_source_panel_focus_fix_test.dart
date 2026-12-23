// The live overlay's «SORGENTI» panel is built inside the player's only
// focus scope, which still holds the «Sorgente» button when the panel mounts,
// so Flutter drops its `autofocus` request (FocusManager's _Autofocus
// .applyIfValid only applies while the scope has no focused child) and every
// key keeps landing on the button: OK toggles the panel shut instead of
// confirming a source, and Back is never seen by the panel's onEsc so it
// bubbles to PlaybackScreen._onKey and hides the whole overlay.
//
// PlaybackScreen already works around this same no-op autofocus everywhere
// else (view.dart's overlay-reveal and settings-panel paths push focus
// explicitly after the frame — see the comments at «the panel's own autofocus
// is a no-op»); the source panel was the one that never got it.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/presentation/widgets/player_overlay.dart';

class _Harness {
  final overlayKey = GlobalKey<PlayerLiveOverlayState>();
  final switched = <String>[];
  // Back presses that reached the player's root Focus, i.e. the ones the
  // overlay's own controls failed to claim.
  int rootBacks = 0;
  bool overlayShown = true;
}

Future<void> _pump(WidgetTester tester, _Harness h) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(MaterialApp(
    home: StatefulBuilder(
      builder: (context, setState) => Scaffold(
        backgroundColor: Colors.black,
        // PlaybackScreen's root Focus (view.dart's Scaffold body): Back hides
        // the overlay while the video plays, and the overlay has no other
        // ancestor in the focus tree — no FocusScope between it and the panel.
        body: Focus(
          autofocus: true,
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent &&
                (event.logicalKey == LogicalKeyboardKey.escape ||
                    event.logicalKey == LogicalKeyboardKey.goBack)) {
              h.rootBacks++;
              setState(() => h.overlayShown = false);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: h.overlayShown
              ? PlayerLiveOverlay(
                  key: h.overlayKey,
                  sourceLabel: 'Canale HD',
                  liveSources: const ['a', 'b', 'c'],
                  liveSourceLabels: const ['Alpha', 'Beta', 'Gamma'],
                  onBack: () {},
                  onOpenSettings: () {},
                  onRestart: () {},
                  onSwitchSource: (srcId, srcLabel) => h.switched.add(srcId),
                )
              : const SizedBox.shrink(),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

/// The user's path to the panel: the player reveals the overlay with focus on
/// «Riavvia» (requestInitialFocus), a Left lands on «Sorgente», OK opens the
/// panel. Returns the «Sorgente» button's node.
Future<FocusNode> _openSourcesPanel(WidgetTester tester, _Harness h) async {
  h.overlayKey.currentState!.requestInitialFocus();
  await tester.pumpAndSettle();
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
  await tester.pumpAndSettle();

  final swap = Focus.of(tester.element(find.text('Sorgente')));
  expect(FocusManager.instance.primaryFocus, swap,
      reason: 'il focus non è su «Sorgente» prima di aprire il pannello');

  await tester.sendKeyEvent(LogicalKeyboardKey.select);
  await tester.pumpAndSettle();
  expect(find.text('SORGENTI'), findsOneWidget);
  return swap;
}

void main() {
  testWidgets('il pannello SORGENTI prende il focus reale sulla prima voce',
      (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await _openSourcesPanel(tester, h);

    expect(FocusManager.instance.primaryFocus,
        Focus.of(tester.element(find.text('Alpha'))),
        reason: 'aprendo SORGENTI il focus reale è rimasto sul pulsante '
            '«Sorgente»: la voce evidenziata non è focalizzata');
  });

  testWidgets(
      'OK su una voce cambia sorgente invece di richiudere il '
      'pannello', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await _openSourcesPanel(tester, h);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(h.switched, ['a']);
    expect(find.text('SORGENTI'), findsNothing);
    expect(h.overlayShown, isTrue);
  });

  testWidgets('Indietro chiude il pannello e non nasconde l\'overlay',
      (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await _openSourcesPanel(tester, h);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('SORGENTI'), findsNothing);
    expect(find.text('IN DIRETTA'), findsOneWidget);
    expect(h.overlayShown, isTrue);
    expect(h.rootBacks, 0,
        reason: 'il Back è arrivato al Focus radice del player: l\'overlay '
            'intero viene nascosto invece del solo pannello');
  });
}
