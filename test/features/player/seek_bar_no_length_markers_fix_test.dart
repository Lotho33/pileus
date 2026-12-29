// While a stream was being prepared its length wasn't known yet, and the
// opening's marker filled the whole bar with orange (Android TV, 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/models/skip_interval.dart';
import 'package:pileus/features/player/presentation/widgets/player_seek_bar.dart';

void main() {
  testWidgets('no markers before the length is known', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    Future<Finder> bar(double dur) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PlayerSeekBar(
            posSec: 0,
            durSec: dur,
            skipIntervals: const [
              SkipInterval(type: SkipType.op, start: 0, end: 20)
            ],
            onSeek: (_) {},
            onScrubStart: () {},
            onScrubEnd: () {},
            focusNode: node,
          ),
        ),
      ));
      return find.byWidgetPredicate((w) =>
          w is CustomPaint &&
          w.painter.runtimeType.toString() == '_SeekBarPainter');
    }

    // Track and thumb only: one rounded rectangle.
    expect(await bar(0), paintsExactlyCountTimes(#drawRRect, 1));
    // Known: the marker's fill and outline too.
    expect(await bar(3600), paintsExactlyCountTimes(#drawRRect, 3));
  });
}
