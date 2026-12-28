import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/playback_auto_retry.dart';

void main() {
  const at = Duration(minutes: 3);

  testWidgets('attempts are spaced out and end', (tester) async {
    final r = PlaybackAutoRetry();
    var made = 0;
    void attempt() => made++;
    for (var i = 0; i < kAutoRetryDelays.length; i++) {
      expect(r.schedule(attempt, at: at), isTrue);
      await tester.pump(kAutoRetryDelays[i] - const Duration(milliseconds: 1));
      expect(made, i);
      await tester.pump(const Duration(milliseconds: 1));
      expect(made, i + 1);
    }
    expect(r.schedule(attempt, at: at), isFalse);
    expect(r.pending, isFalse);
  });

  testWidgets('a tick at the resume point is not a recovery, moving on is',
      (tester) async {
    final r = PlaybackAutoRetry(delays: const [Duration(seconds: 1)]);
    expect(r.schedule(() {}, at: at), isTrue);
    await tester.pump(const Duration(seconds: 1));
    r.progressed(at + const Duration(seconds: 1));
    expect(r.schedule(() {}, at: at), isFalse);
    r.progressed(at + const Duration(seconds: 6));
    expect(r.started, isFalse);
    expect(r.schedule(() {}, at: at), isTrue);
    r.cancel();
  });

  testWidgets('postponing does not use up an attempt', (tester) async {
    final r = PlaybackAutoRetry(
        delays: const [Duration(seconds: 1), Duration(seconds: 1)]);
    r.schedule(() {}, at: at);
    for (var i = 0; i < 5; i++) {
      r.postpone(() {});
      await tester.pump(const Duration(seconds: 5));
    }
    expect(r.schedule(() {}, at: at), isTrue);
    r.cancel();
    await tester.pump(const Duration(minutes: 1));
  });

  test('engine errors are not shown as they are', () {
    const exo = 'Video player had error androidx.media3.exoplayer.'
        'ExoPlaybackException: Source error';
    expect(friendlyPlaybackError(exo), startsWith('La sorgente non risponde'));
    expect(looksLikeDecoderError(exo), isFalse);
    const dec = 'Video player had error androidx.media3.exoplayer.'
        'ExoPlaybackException: MediaCodecVideoRenderer error';
    expect(friendlyPlaybackError(dec), contains('formato'));
    expect(looksLikeDecoderError(dec), isTrue);
    expect(friendlyPlaybackError('Server non raggiungibile.'),
        'Server non raggiungibile.');
  });
}
