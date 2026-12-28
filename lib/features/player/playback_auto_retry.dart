import 'dart:async';

/// Reopens a title whose playback was interrupted (network gone, source not
/// answering), a few times and further and further apart, so that a short
/// outage ends by itself instead of on the error overlay.
///
/// Meant for a title that WAS playing: a first open that fails is answered to
/// the user straight away, they have just asked for it.
class PlaybackAutoRetry {
  PlaybackAutoRetry({this.delays = kAutoRetryDelays});

  final List<Duration> delays;
  Timer? _timer;
  int _used = 0;
  Duration? _from;

  /// A new attempt is on its way.
  bool get pending => _timer?.isActive ?? false;

  /// An interruption is being dealt with: attempts made, playback not yet
  /// moving again.
  bool get started => _from != null;

  /// Plans the next attempt; false once they are all used up. [at] is where
  /// playback stopped, see [progressed].
  bool schedule(void Function() attempt, {required Duration at}) {
    _timer?.cancel();
    if (_used >= delays.length) return false;
    _from ??= at;
    _timer = Timer(delays[_used++], attempt);
    return true;
  }

  /// Puts off an attempt that can't run now (app in the background) without
  /// using one up.
  void postpone(void Function() attempt,
      [Duration by = const Duration(seconds: 5)]) {
    _timer?.cancel();
    _timer = Timer(by, attempt);
  }

  /// Playback is at [pos]: once it has really moved on from where it stopped,
  /// the next interruption starts from the first delay again. A tick at the
  /// resume point alone proves nothing.
  void progressed(Duration pos) {
    final from = _from;
    if (from == null) return;
    if ((pos - from).abs() >= const Duration(seconds: 5)) reset();
  }

  /// Drops the planned attempt, keeping count of those already made.
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }

  void reset() {
    cancel();
    _used = 0;
    _from = null;
  }
}

/// About two and a half minutes in all.
const kAutoRetryDelays = [
  Duration(seconds: 2),
  Duration(seconds: 4),
  Duration(seconds: 8),
  Duration(seconds: 15),
  Duration(seconds: 30),
  Duration(seconds: 45),
  Duration(seconds: 45),
];

final _decoderError =
    RegExp('decoder|renderer|codec|unsupported', caseSensitive: false);
final _engineError = RegExp(
    r'exception|had error|source error|failed to (open|recognize)|'
    r'loading failed|https?:|tcp:|tls:|ffmpeg|lavf',
    caseSensitive: false);

/// True for an error of the device's own decoder: opening the same source
/// again would only fail again.
bool looksLikeDecoderError(String message) => _decoderError.hasMatch(message);

/// The text to show for [message]: the engines report errors with their own
/// class names ("Video player had error androidx.media3…"), which say nothing
/// to the user. Messages already written for them pass through.
String friendlyPlaybackError(String message) {
  if (!_engineError.hasMatch(message)) {
    return looksLikeDecoderError(message)
        ? 'Questo dispositivo non riesce a leggere il formato del video.'
        : message;
  }
  return looksLikeDecoderError(message)
      ? 'Questo dispositivo non riesce a leggere il formato del video.'
      : 'La sorgente non risponde. Controlla la rete o prova '
          "un'altra sorgente.";
}
