import 'dart:math' as math;

import '../settings/data/autoplay_options.dart';
import '../settings/data/settings_repository.dart';
import 'models/skip_interval.dart';
import 'next_episode_countdown.dart';

/// What «Salta la sigla da solo» does at one position tick.
class AutoSkipTick {
  /// Seconds left before the skip, null when none is coming.
  final int? left;

  /// Skip now, to here.
  final Duration? seekTo;

  const AutoSkipTick({this.left, this.seekTo});
}

/// When the opening or the recap under the playhead is skipped without a key
/// press. Fed with the position while the video is really playing, so the
/// count is playback time: a pause or a rebuffer stops it. The ending is not
/// its business: that is the next episode's countdown.
///
/// Same rules as pileus-vega's src/player/autoSkip.ts.
class AutoSkip {
  /// A step longer than this between two ticks is a seek (they come every
  /// 0.25-1 s, at up to 2× speed).
  static const _jumpSec = 4.0;

  /// Engines report a position a hair behind the last one after a rebuffer.
  static const _jitterSec = 0.5;

  // Already skipped, cancelled or played through: never again by itself.
  final _done = <String>{};
  String? _key;
  double _from = 0;
  double _last = 0;

  static String _keyOf(SkipInterval i) => '${i.type.name}:${i.start}';

  /// Another episode. A reopened stream or another source keeps what was done.
  void reset() {
    _done.clear();
    _key = null;
  }

  /// The user chose (skipped, went back, closed the button): not by itself
  /// any more.
  void settle(SkipInterval interval) {
    _done.add(_keyOf(interval));
    _key = null;
  }

  /// «Subito» is about to skip this one: its button must not even appear.
  bool skipsAtOnce(SkipInterval interval, int? sec) =>
      sec == 0 &&
      interval.type != SkipType.ed &&
      !_done.contains(_keyOf(interval));

  AutoSkipTick tick(Duration position, SkipInterval? interval, int? sec) {
    final pos = position.inMilliseconds / 1000;
    final target = interval?.type == SkipType.ed ? null : interval;
    final key = target == null ? null : _keyOf(target);
    if (_key != null && _key != key) {
      // Left behind: coming back to it is to watch it.
      _done.add(_key!);
      _key = null;
    }
    if (target == null || _done.contains(key)) return const AutoSkipTick();
    // Entered it, or moved inside it: the count starts from here.
    if (_key == null || pos < _last - _jitterSec || pos - _last > _jumpSec) {
      _key = key;
      _from = pos;
    }
    _last = pos;
    // The button goes away a second before the end (activeSkipInterval): the
    // count must fit before that, or the opening just plays on.
    if (sec == null || target.end - 1 - _from < sec) {
      return const AutoSkipTick();
    }
    final left = sec - (pos - _from);
    if (left > 0) return AutoSkipTick(left: math.min(sec, left.ceil()));
    settle(target);
    return AutoSkipTick(
        seekTo: Duration(milliseconds: (target.end * 1000).round()));
  }
}

/// The profile's "autoplay" choices as one playback uses them, shared by the
/// four playback screens.
class PlayerAutoplay {
  final SettingsRepository _settings;

  /// Songs, podcasts and lives ignore both choices.
  final bool enabled;

  PlayerAutoplay(this._settings, {required this.enabled});

  final skip = AutoSkip();
  bool _ended = false;

  int? get skipIntroSec => enabled ? _settings.getSkipIntroSec() : null;
  int? get nextEpisodeSec => enabled ? _settings.getNextEpisodeSec() : null;

  /// Another episode is about to play.
  void newEpisode() {
    skip.reset();
    _ended = false;
  }

  /// «Mai da solo» reached the end of the file: true once per arrival, the
  /// screen then pauses on the last picture and brings the banner back.
  bool arrivedAtEnd(NextEpisodeTick tick) {
    final arrived = tick.ended && !_ended;
    _ended = tick.ended;
    return arrived;
  }

  /// Held there: Play would start the finished file over, so it goes on to
  /// the next episode instead. Not after a seek back.
  bool heldAtEnd(Duration position, Duration duration) =>
      _ended && duration - position <= const Duration(seconds: 2);
}

/// «Salta sigla (5 s)» — the skip button while [left] seconds are being
/// counted, its plain label otherwise.
String skipLabel(SkipInterval interval, int? left) =>
    left == null ? interval.label : '${interval.label} ($left s)';

/// The next-episode banner's first line ([kNextEpisodeNever]: no countdown).
String nextEpisodeBannerTitle(int secs) => secs == kNextEpisodeNever
    ? 'Prossimo episodio'
    : 'Prossimo episodio in ${secs}s';
