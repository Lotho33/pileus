import 'dart:io';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/models/duration_format.dart';
import 'package:pileus/features/player/presentation/widgets/player_seek_bar.dart';

/// Scrub, then ±10 s: the step must start from where the user put the
/// playhead, not from the position the engine still reports.
///
/// The engine's reported position lags a seek() by a few hundred ms. The
/// mobile screen already knows it — _optimisticSeekTarget (see its comment
/// next to the field declaration) exists so two quick ±10 taps don't both
/// read the same stale position — but the seek bar's onSeek never set it, so
/// a "+10 s" tap during that window stepped from the *old* position: scrub
/// to 40:00 while the engine still reports 20:00, then +10 s → 20:10.
///
/// Same for the bar itself: on release the drag preview was dropped at once,
/// so the thumb and the elapsed label snapped back to the stale posSec until
/// the engine caught up, while the D-pad commit path (_commitPending) keeps
/// its preview for 1200 ms.
///
/// No widget test can drive the screen: it builds its engine with the
/// PlayerEngine.create() factory, which is not injectable (same reason
/// episode_prefetch_dispose_fix_test.dart has none). So the screen half reads
/// the real source, and runs a transcription of the two handlers beside it —
/// the transcription is gated on what the real source says, so it fails while
/// onSeek omits the optimistic target. The bar half is a real widget test.
void main() {
  // The bar is 800px wide and inset by the focused thumb's halo (20px) on
  // each side: frac = (dx - 20) / 760.
  const kInset = 20.0;
  const kTrackWidth = 760.0;
  const kEnginePosSec = 1200.0; // 20:00 — what the engine still reports
  const kScrubSec = 2400.0; // 40:00 — where the user drags to
  const kDurSec = 3600.0;

  late List<double> seeks;
  late FocusNode node;

  Future<void> pumpBar(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: kInset * 2 + kTrackWidth,
            child: PlayerSeekBar(
              posSec: kEnginePosSec,
              durSec: kDurSec,
              skipIntervals: const [],
              onSeek: seeks.add,
              focusNode: node,
            ),
          ),
        ),
      ),
    ));
    node.requestFocus();
    await tester.pump();
  }

  setUp(() {
    seeks = [];
    node = FocusNode();
  });

  tearDown(() => node.dispose());

  testWidgets(
      'the scrubbed position stays on the bar until the engine catches up',
      (tester) async {
    await pumpBar(tester);
    final start = tester.getCenter(find.byType(PlayerSeekBar));
    final gesture = await tester.startGesture(start);
    // First move only crosses the drag threshold; the second lands the drag.
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture
        .moveTo(Offset(kInset + kTrackWidth * (kScrubSec / kDurSec), start.dy));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(seeks, [closeTo(kScrubSec, 1.0)],
        reason: 'releasing the drag seeks to where it was dragged to');
    // Same millisecond conversion as the bar's own label (_fmt).
    final scrubbed = formatPlaybackDuration(
        Duration(milliseconds: (seeks.single * 1000).toInt()));
    expect(scrubbed, isNot('20:00'));
    // The engine has not reported the new position yet, so the bar must still
    // show where the user dragged to (40:00) — dropping the preview here
    // snapped it back to 20:00 for the few hundred ms the seek takes, right
    // under the user's finger.
    expect(find.text(scrubbed), findsOneWidget,
        reason: 'the elapsed label must keep following the scrubbed position');
    expect(find.text('20:00'), findsNothing,
        reason: 'the bar must not bounce back to the stale engine position');

    // …and only then does the stale engine position take over again.
    await tester.pump(const Duration(milliseconds: 1300));
    expect(find.text('20:00'), findsOneWidget,
        reason: 'the optimistic preview still expires if the seek is dropped');
  });

  // ── The mobile screen half ────────────────────────────────────────────────

  test("the seek bar's onSeek arms the optimistic target _seekBy reads", () {
    final src = File(kScreen).readAsStringSync();
    final onSeek = _body(src, 'onSeek: (v) {');
    expect(onSeek, isNotNull, reason: '$kScreen: no seek bar onSeek handler');
    // _seekBy is the ±10 s / PiP path: it steps from
    // (_optimisticSeekTarget ?? _engine.position) and clears the target after
    // 1200 ms. A scrub must leave the same target behind, or a step taken
    // while the engine is still lagging measures from the old position.
    expect(onSeek, contains('_optimisticSeekTarget'),
        reason: 'onSeek must set _optimisticSeekTarget, or the next ±10 s '
            'steps from the position the engine still reports');
    expect(onSeek, contains('_optimisticSeekClearTimer'),
        reason: 'onSeek must re-arm the 1200 ms clear timer, or a dropped '
            'seek leaves a stale target behind');
  });

  test('a ±10 s tap right after a scrub steps from 40:00, not from 20:00', () {
    // Gated on the real source: without the assignment in onSeek this runs
    // the pre-fix path and reports 20:10.
    final setsTarget =
        (_body(File(kScreen).readAsStringSync(), 'onSeek: (v) {') ?? '')
            .contains('_optimisticSeekTarget');
    expect(_stepAfterScrub(setsOptimisticTarget: setsTarget),
        const Duration(minutes: 40, seconds: 10),
        reason: 'scrub to 40:00, then "+10 s" while the engine still reports '
            '20:00 must land on 40:10 — 20:10 rewinds the film by 20 minutes');
  });
}

const kScreen = 'lib/mobile/mobile_playback_screen.dart';

/// The body of the first [marker] in [src], braces balanced.
String? _body(String src, String marker) {
  final from = src.indexOf(marker);
  if (from < 0) return null;
  var depth = 0;
  for (var i = from; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) return src.substring(from, i + 1);
  }
  return null;
}

/// Transcription of the two handlers of lib/mobile/mobile_playback_screen.dart:
/// the PlayerSeekBar onSeek callback (line ~1722) and _seekBy (line ~767),
/// with _optimisticSeekTarget / _optimisticSeekClearTimer and an engine whose
/// position stream is frozen at 20:00 for the 400 ms a seek takes.
Duration _stepAfterScrub({required bool setsOptimisticTarget}) {
  var enginePosition = const Duration(minutes: 20); // never updated in time
  Duration? optimisticSeekTarget;
  final seeks = <Duration>[];
  void engineSeek(Duration t) => seeks.add(t);

  // onSeek: the bar's release at 40:00.
  const target = Duration(minutes: 40);
  engineSeek(target);
  if (setsOptimisticTarget) optimisticSeekTarget = target;

  // 400 ms later the "+10 s" button: _seekBy.
  final base = optimisticSeekTarget ?? enginePosition;
  var stepped = base + const Duration(seconds: 10);
  if (stepped < Duration.zero) stepped = Duration.zero;
  engineSeek(stepped);
  return seeks.last;
}
