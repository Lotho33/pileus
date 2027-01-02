import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/utils/mpv_volume.dart';

/// The volume in dB, for a cursor at [percent]: mpv cubes its own property.
double _db(double percent) =>
    20 * 3 * math.log(mpvVolume(percent) / 100) / math.ln10;

void main() {
  test('mute, whole and boost are mpv\'s own', () {
    for (final v in [0.0, 100.0, 130.0, 200.0]) {
      expect(mpvVolume(v), v);
      expect(volumeFromMpv(v), v);
    }
  });

  test('the bottom of the cursor is heard', () {
    expect(_db(50), closeTo(-9, .1));
    expect(_db(15), closeTo(-24.7, .1)); // was -49.4
    expect(_db(5), closeTo(-39, .1)); // was -78
  });

  test('always up, and back to the same cursor', () {
    for (var v = 1.0; v <= 200; v++) {
      expect(mpvVolume(v), greaterThan(mpvVolume(v - 1)));
      expect(volumeFromMpv(mpvVolume(v)), closeTo(v, 1e-9));
    }
  });
}
