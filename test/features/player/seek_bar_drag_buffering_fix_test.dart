// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/presentation/widgets/player_seek_bar.dart';

/// Touch scrub on the TV seek bar interrupted by buffering.
///
/// The D-pad path already commits a scrub on KeyUp even while the bar is
/// disabled (buffering) — see "release still stops the hold while the bar is
/// disabled" in player_seek_bar_test.dart. The touch drag gated its *end*
/// callback on `widget.disabled` too, so a drag still in flight when buffering
/// starts stopped firing onScrubEnd: playback stayed paused (the caller resumes
/// only in onScrubEnd), the previewed position was never committed, and
/// `_scrubbing` stayed true — so no later drag could reopen the pair either.
void main() {
  late List<double> seeks;
  late int scrubStarts;
  late int scrubEnds;
  late FocusNode node;

  Future<void> pumpBar(WidgetTester tester, {bool disabled = false}) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 800,
            child: PlayerSeekBar(
              posSec: 100,
              durSec: 3600,
              skipIntervals: const [],
              onSeek: seeks.add,
              onScrubStart: () => scrubStarts++,
              onScrubEnd: () => scrubEnds++,
              focusNode: node,
              disabled: disabled,
            ),
          ),
        ),
      ),
    ));
    node.requestFocus();
    await tester.pump();
  }

  // Two moves: the first only crosses the drag threshold (DragStartBehavior
  // .start → onStart, no update), the second is the first onDragUpdate.
  Future<TestGesture> startDragAt(WidgetTester tester) async {
    final gesture =
        await tester.startGesture(tester.getCenter(find.byType(PlayerSeekBar)));
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    return gesture;
  }

  setUp(() {
    seeks = [];
    scrubStarts = 0;
    scrubEnds = 0;
    node = FocusNode();
  });

  tearDown(() => node.dispose());

  testWidgets('a drag interrupted by disabled=true still ends the scrub',
      (tester) async {
    await pumpBar(tester);
    final gesture = await startDragAt(tester);
    expect(scrubStarts, 1, reason: 'the drag opened a scrub');

    // Playback starts buffering mid-drag (uiState.buffering → disabled).
    await pumpBar(tester, disabled: true);
    await gesture.up();
    await tester.pump();

    expect(scrubEnds, 1,
        reason: 'lifting the finger must close the scrub, as KeyUp does');
    // The position reached while the drag was still live is the one committed.
    // Center of an 800px bar, inset 20 → (460 - 20) / 760 of 3600s.
    expect(seeks, [closeTo(2084.21, 0.5)]);
  });

  testWidgets('a later drag still works after an interrupted one',
      (tester) async {
    await pumpBar(tester);
    final first = await startDragAt(tester);
    await pumpBar(tester, disabled: true);
    await first.up();
    await tester.pump();

    // Buffering clears: a fresh drag must open a new scrub pair again
    // (an unclosed scrub left _scrubbing true and swallowed it).
    await pumpBar(tester);
    final second = await startDragAt(tester);
    await second.up();
    await tester.pump();

    expect(scrubStarts, 2);
    expect(scrubEnds, 2);
    expect(seeks, hasLength(2));
  });

  testWidgets('a drag that starts while disabled still does nothing',
      (tester) async {
    await pumpBar(tester, disabled: true);
    final gesture = await startDragAt(tester);
    await gesture.up();
    await tester.pump();
    expect(scrubStarts, 0);
    expect(scrubEnds, 0);
    expect(seeks, isEmpty);
  });
}
