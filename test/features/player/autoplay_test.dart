import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/player/autoplay.dart';
import 'package:pileus/features/player/models/skip_interval.dart';
import 'package:pileus/features/player/next_episode_countdown.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const op = SkipInterval(type: SkipType.op, start: 60, end: 150);
  const recap = SkipInterval(type: SkipType.recap, start: 0, end: 40);
  const ed = SkipInterval(type: SkipType.ed, start: 1300, end: 1390);
  Duration at(double s) => Duration(milliseconds: (s * 1000).round());

  late AutoSkip auto;
  setUp(() => auto = AutoSkip());

  AutoSkipTick tick(double pos, int? sec, [List<SkipInterval>? skips]) =>
      auto.tick(
          at(pos), activeSkipInterval(skips ?? [recap, op, ed], at(pos)), sec);

  /// Plays [from]..[to] every half second; the ticks that skip.
  List<(double, Duration)> play(double from, double to, int? sec,
      [List<SkipInterval>? skips]) {
    final out = <(double, Duration)>[];
    for (var t = from; t <= to; t += 0.5) {
      final s = tick(t, sec, skips).seekTo;
      if (s != null) out.add((t, s));
    }
    return out;
  }

  test('off: nothing counted, nothing skipped', () {
    expect(tick(60, null).left, isNull);
    expect(play(50, 160, null), isEmpty);
  });

  test('counts the chosen seconds of playback, then skips to the end', () {
    expect(tick(60, 5).left, 5);
    expect(tick(60.5, 5).left, 5);
    expect(tick(61, 5).left, 4);
    expect(tick(64.5, 5).left, 1);
    expect(tick(65, 5).seekTo, at(150));
    expect(tick(65.2, 5).left, isNull);
  });

  test('«Subito» skips on the first tick, its button never shown', () {
    expect(auto.skipsAtOnce(op, 0), isTrue);
    expect(auto.skipsAtOnce(op, 3), isFalse);
    expect(auto.skipsAtOnce(ed, 0), isFalse);
    expect(tick(60, 0).seekTo, at(150));
    // Seen again: watched, with the button.
    expect(auto.skipsAtOnce(op, 0), isFalse);
  });

  test('the recap too, the ending never', () {
    expect(play(0.5, 10, 3), [(3.5, at(40))]);
    expect(play(1290, 1400, 0), isEmpty);
  });

  test('a pause stops the count: no ticks, same position after', () {
    tick(60, 5);
    expect(tick(62, 5).left, 3);
    expect(tick(62, 5).left, 3);
    expect(tick(62.3, 5).left, 3);
  });

  test('a position a hair behind does not start the count over', () {
    tick(60, 5);
    tick(63, 5);
    expect(tick(62.8, 5).left, 3);
  });

  test('once per opening: coming back to it is to watch it', () {
    expect(play(60, 66, 5), hasLength(1));
    tick(151, 5);
    expect(play(60, 148, 5), isEmpty);
  });

  test('played through or jumped over: not skipped on the way back', () {
    tick(60, 10);
    tick(200, 10);
    expect(play(60, 148, 10), isEmpty);
  });

  test('cancelled: only that opening', () {
    tick(1, 5);
    auto.settle(recap);
    expect(play(1.5, 38, 5), isEmpty);
    expect(play(60, 70, 5), hasLength(1));
  });

  test('landing in the middle: the count starts there', () {
    expect(play(100, 110, 5), [(105, at(150))]);
  });

  test('moving inside it starts the count over', () {
    tick(60, 5);
    tick(63, 5);
    expect(tick(80, 5).left, 5);
    expect(tick(70, 5).left, 5);
  });

  test('fewer seconds left than the count plus one: nothing', () {
    expect(tick(144.5, 5).left, isNull);
    expect(play(145, 149, 5), isEmpty);
    auto.reset();
    expect(tick(144, 5).left, 5);
  });

  test('another source keeps what was done, another episode does not', () {
    expect(play(60, 66, 5), hasLength(1));
    // Reopened: same opening, no reset.
    expect(play(60, 66, 5), isEmpty);
    auto.reset();
    expect(play(60, 66, 5), hasLength(1));
  });

  test('labels', () {
    expect(skipLabel(op, 5), 'Salta sigla (5 s)');
    expect(skipLabel(op, null), 'Salta sigla');
    expect(nextEpisodeBannerTitle(5), 'Prossimo episodio in 5s');
    expect(nextEpisodeBannerTitle(-1), 'Prossimo episodio');
  });

  group('PlayerAutoplay', () {
    late SettingsRepository settings;
    setUp(() async {
      SharedPreferences.setMockInitialValues({
        'settings.profilePrefsBlob@p1':
            '{"v":1,"autoplay":{"skipIntroSec":5,"nextEpisodeSec":-1}}'
      });
      settings = SettingsRepository(await SharedPreferences.getInstance(),
          AuthInterceptor()..setCredentials('jwt', 'p1'), (_, __) async {});
    });

    test('music, podcasts and lives ignore both choices', () {
      final off = PlayerAutoplay(settings, enabled: false);
      expect(off.skipIntroSec, isNull);
      expect(off.nextEpisodeSec, isNull);
      final on = PlayerAutoplay(settings, enabled: true);
      expect(on.skipIntroSec, 5);
      expect(on.nextEpisodeSec, -1);
    });

    test('the end is held once, until a seek back or another episode', () {
      final a = PlayerAutoplay(settings, enabled: true);
      const dur = Duration(minutes: 24);
      const end = NextEpisodeTick(ended: true);
      expect(a.heldAtEnd(dur, dur), isFalse);
      expect(a.arrivedAtEnd(end), isTrue);
      expect(a.arrivedAtEnd(end), isFalse);
      expect(a.heldAtEnd(dur, dur), isTrue);
      // Sought back while paused, before any tick.
      expect(a.heldAtEnd(const Duration(minutes: 23), dur), isFalse);
      expect(a.arrivedAtEnd(const NextEpisodeTick()), isFalse);
      expect(a.heldAtEnd(dur, dur), isFalse);
      expect(a.arrivedAtEnd(end), isTrue);
      a.newEpisode();
      expect(a.heldAtEnd(dur, dur), isFalse);
    });
  });
}
