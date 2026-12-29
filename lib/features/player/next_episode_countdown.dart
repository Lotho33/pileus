import 'dart:math' as math;

import '../settings/data/autoplay_options.dart';
import 'models/skip_interval.dart';
import 'player_tuning.dart';

/// What the "prossimo episodio" countdown should do at one position tick.
class NextEpisodeTick {
  /// Seconds shown on the banner, or null to hide it; [kNextEpisodeNever]
  /// shows it with no countdown.
  final int? bannerSecs;

  /// Time to move on to the next episode.
  final bool advance;

  /// The end of the file, with nothing allowed to start by itself: hold the
  /// last picture.
  final bool ended;

  const NextEpisodeTick(
      {this.bannerSecs, this.advance = false, this.ended = false});
}

/// The next-episode countdown, shared by the four playback screens. Two
/// things start it:
///  - the ending (an `ed` skip marker): a [kOutroCountdownSec] countdown from
///    the moment the credits begin, measured in playback time so pausing
///    pauses it too. It only runs inside the marker — an ending shorter than
///    the countdown just plays on (a post-credits scene stays watchable);
///  - the last [kNextEpisodeBannerWindowSec] of the file, as before.
/// When both apply, the shorter one is shown.
///
/// [dismissed]: the user closed the banner for this episode — it stays
/// hidden and the ending no longer advances, but the end of the file still
/// does (the screen has nothing else left to play).
///
/// [nextSec] is the profile's choice (autoplay_options.dart): its seconds
/// replace both times. [kNextEpisodeNever] offers the episode where the
/// countdown would be and never advances, not even at the end of the file.
///
/// The caller checks there IS a next episode and that the duration is long
/// enough (kMinDurationForEndOfEpisodeLogicSec) before asking.
NextEpisodeTick nextEpisodeTick({
  required Duration position,
  required Duration duration,
  required List<SkipInterval> skips,
  bool dismissed = false,
  int? nextSec,
}) {
  final remaining = duration.inSeconds - position.inSeconds;
  if (nextSec == kNextEpisodeNever) {
    final offered = remaining <= kNextEpisodeBannerWindowSec ||
        activeSkipInterval(skips, position)?.type == SkipType.ed;
    return NextEpisodeTick(
      bannerSecs: offered && !dismissed ? kNextEpisodeNever : null,
      // Not every engine reports the very last position.
      ended: remaining <= 0 ||
          duration - position <= const Duration(milliseconds: 500),
    );
  }
  if (remaining <= 0) return const NextEpisodeTick(advance: true);

  int? outroLeft;
  final active = activeSkipInterval(skips, position);
  if (active != null && active.type == SkipType.ed) {
    final elapsed = position.inMilliseconds / 1000.0 - active.start;
    outroLeft = math.max(0, ((nextSec ?? kOutroCountdownSec) - elapsed).ceil());
  }
  if (outroLeft == 0 && !dismissed) {
    return const NextEpisodeTick(advance: true);
  }
  if (dismissed) return const NextEpisodeTick();

  final candidates = [
    if (remaining <= (nextSec ?? kNextEpisodeBannerWindowSec)) remaining,
    if (outroLeft != null) outroLeft,
  ];
  return NextEpisodeTick(
      bannerSecs: candidates.isEmpty ? null : candidates.reduce(math.min));
}
