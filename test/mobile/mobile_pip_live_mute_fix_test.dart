import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/pip.dart';

/// The PiP window of a live stream must carry a single button (mute / audio
/// back on): −10 s, play/pause and +10 s are video-only, and an empty list
/// would let Android show its own media-session commands instead.
void main() {
  group('PiP window buttons', () {
    test('a live gets the mute button, and only that one', () {
      expect(Pip.actions(live: true), <String>['mute']);
    });

    test('a live never offers seek or pause', () {
      final live = Pip.actions(live: true);
      for (final a in const ['rewind', 'forward', 'toggle']) {
        expect(live, isNot(contains(a)), reason: 'live showed "$a"');
      }
    });

    test('a live is not left without buttons of its own', () {
      expect(Pip.actions(live: true), isNotEmpty);
    });

    test('a video keeps −10 s, play/pause and +10 s', () {
      expect(Pip.actions(live: false), <String>['rewind', 'toggle', 'forward']);
    });
  });
}
