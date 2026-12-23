// The Info panel's runtime after an in-place episode switch.
//
// TV (playback_screen/view.dart) and web (web_playback_screen.dart) build the
// panel from their *launch* arguments and never refresh the length across an
// in-place switch, so `playerInfoBase` still carries the pilot's "1 h" while
// episode 2 (42 min) is playing. mergePlayerInfo used to skip the episode's
// own runtime whenever the base already had one, so the wrong value stayed on
// screen for the rest of the session.
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart';
import 'package:pileus/features/player/player_info.dart';

void main() {
  test('the episode details replace the stale runtime the player carries', () {
    final base = playerInfoBase(
      title: 'Il pilota',
      showTitle: 'Serie',
      seasonNumber: 1,
      episodeNumber: 2,
      durationSeconds: 3600,
    );
    expect(base.facts, ['1 h']);

    final full = mergePlayerInfo(
      base,
      item: DetailsResponse(episode: EpisodeDetails(duration: 42)),
    );

    expect(full.facts, ['42 min']);
  });

  test('the year and the rating keep their place around the new runtime', () {
    final base = playerInfoBase(
      title: 'Il pilota',
      year: 2008,
      rating: 8.1,
      durationSeconds: 3600,
    );
    final full = mergePlayerInfo(
      base,
      item: DetailsResponse(episode: EpisodeDetails(duration: 42)),
    );

    expect(full.facts, ['2008', '42 min', '★ 8.1']);
  });

  test('an episode with no runtime of its own keeps what the player carries',
      () {
    final base = playerInfoBase(
      title: 'Il pilota',
      durationSeconds: 3600,
    );
    final full = mergePlayerInfo(
      base,
      item: DetailsResponse(episode: EpisodeDetails(plot: 'Un ladro…')),
    );

    expect(full.facts, ['1 h']);
    expect(full.plot, 'Un ladro…');
  });
}
