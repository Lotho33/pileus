import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/settings/data/autoplay_options.dart';
import 'package:pileus/features/settings/data/profile_prefs.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The "autoplay" block of the profile's blob, shared with the other apps.
void main() {
  ProfilePrefs of(String autoplay) =>
      ProfilePrefs.fromJson('{"v":1,"autoplay":$autoplay}');
  Map<String, dynamic> out(ProfilePrefs p) =>
      jsonDecode(p.toJson()) as Map<String, dynamic>;

  test('an old blob without the block: factory, and nothing is added', () {
    final p = ProfilePrefs.fromJson('{"v":1,"playback":{"language":"it"}}');
    expect(p.skipIntroSec, isNull);
    expect(p.nextEpisodeSec, isNull);
    expect(out(p).containsKey('autoplay'), isFalse);
  });

  test('every listed value is read', () {
    for (final v in kSkipIntroOptions.whereType<int>()) {
      expect(of('{"skipIntroSec":$v}').skipIntroSec, v);
    }
    for (final v in kNextEpisodeOptions.whereType<int>()) {
      expect(of('{"nextEpisodeSec":$v}').nextEpisodeSec, v);
    }
  });

  test('anything else is the factory behaviour', () {
    for (final v in ['-1', '4', '-2', '"5"', 'null', 'true', '5.5', '[5]']) {
      expect(of('{"skipIntroSec":$v}').skipIntroSec, isNull, reason: v);
    }
    for (final v in ['0', '3', '-2', '"5"', 'null', 'true', '{}']) {
      expect(of('{"nextEpisodeSec":$v}').nextEpisodeSec, isNull, reason: v);
    }
    expect(of('5').skipIntroSec, isNull);
    // And the rest of the blob survives it.
    expect(
        ProfilePrefs.fromJson('{"autoplay":[],"playback":{"language":"it"}}')
            .preferredLanguage,
        'it');
  });

  test('the factory choice removes the key, the last one the block', () {
    final p = of('{"skipIntroSec":5,"nextEpisodeSec":10}');
    final one = p.withAutoplay('skipIntroSec', null);
    expect(out(one)['autoplay'], {'nextEpisodeSec': 10});
    expect(one.withAutoplay('nextEpisodeSec', null).isEmpty, isTrue);
    expect(one.withAutoplay('nextEpisodeSec', null).toJson(), '{}');
  });

  test('unknown keys and blocks survive a change', () {
    final p = ProfilePrefs.fromJson(
        '{"v":1,"autoplay":{"skipIntroSec":5,"future":{"a":1}},"new":[1]}');
    final o = out(p.withAutoplay('skipIntroSec', 0));
    expect(o['autoplay'], {
      'skipIntroSec': 0,
      'future': {'a': 1}
    });
    expect(o['new'], [1]);
  });

  test('a block holding only the new choices is not an empty blob', () {
    expect(of('{"skipIntroSec":5}').isEmpty, isFalse);
  });

  test('the other edits keep it', () {
    final p = of('{"skipIntroSec":5,"nextEpisodeSec":-1}');
    for (final q in [
      p.copyWith(preferredLanguage: 'original'),
      p.withDeviceSubtitle('tv', 'fontSize', 40.0),
    ]) {
      expect(q.skipIntroSec, 5);
      expect(q.nextEpisodeSec, kNextEpisodeNever);
    }
  });

  test('the repository saves for the profile and pushes to the server',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(prefs, DeviceSession()..deviceId = 'tv-1');
    final pushed = <String>[];
    final repo = SettingsRepository(
        prefs,
        AuthInterceptor()..setCredentials('jwt', 'p1'),
        (_, json) async => pushed.add(json));
    expect(repo.getSkipIntroSec(), isNull);
    await repo.setSkipIntroSec(3);
    await repo.setNextEpisodeSec(kNextEpisodeNever);
    expect(repo.getSkipIntroSec(), 3);
    expect(repo.getNextEpisodeSec(), kNextEpisodeNever);
    await Future<void>.delayed(const Duration(seconds: 2));
    expect((jsonDecode(pushed.last) as Map)['autoplay'],
        {'skipIntroSec': 3, 'nextEpisodeSec': -1});
    await repo.setSkipIntroSec(null);
    expect(repo.getSkipIntroSec(), isNull);
    repo.dispose();
  });
}
