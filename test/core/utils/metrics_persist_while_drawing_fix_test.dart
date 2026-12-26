import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/utils/perf_log.dart';
import 'package:pileus/core/utils/metrics.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// [ms] on the UI thread, then [raster] on the GPU thread.
FrameTiming frame(int ms) => FrameTiming(
      vsyncStart: 0,
      buildStart: 0,
      buildFinish: ms * 1000,
      rasterStart: ms * 1000,
      rasterFinish: ms * 1000,
      rasterFinishWallTime: ms * 1000,
    );

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    Metrics.resetForTest();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    Metrics.attach(prefs);
  });

  tearDown(() {
    Metrics.resetForTest();
    perfScreen = '?';
  });

  testWidgets('metrics are saved while a screen keeps drawing', (tester) async {
    perfScreen = '/player/p/1';
    for (var i = 0; i < 625; i++) {
      Metrics.recordFrames([frame(10)]);
      await tester.pump(const Duration(milliseconds: 16));
      if (i == 149) {
        // 2.4 s of frames and not one quiet second: the first window is due
        // on disk, otherwise a killed process loses the whole session.
        expect(prefs.getString('metrics.samples.v1'), isNotNull,
            reason: 'samples never written while the screen keeps drawing');
        expect(prefs.getString('metrics.fluidity.v1'), isNotNull,
            reason: 'fluidity never written while the screen keeps drawing');
      }
    }
    expect(Metrics.fluidity().first.frames, 625);

    // And once it goes quiet the last window is written out in full.
    await tester.pump(const Duration(seconds: 3));
    final saved = jsonDecode(prefs.getString('metrics.fluidity.v1')!)
        as Map<String, dynamic>;
    expect(saved['player'], [625, 0, 0]);
  });
}
