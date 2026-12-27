import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _blobKey = 'settings.profilePrefsBlob@p1';
const _dirtyKey = 'settings.profilePrefsBlob.dirty@p1';

/// A dirty flag means "this device has an edit the server never saw", not
/// "this device's copy is the newest one": while the phone was offline the
/// tablet may have written its own value. Retrying the stale copy blindly
/// pushes it over the newer server value, silently.
void main() {
  test('a stale local copy is not re-pushed over a newer server value',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(prefs, DeviceSession()..deviceId = 'phone-1');

    final pushed = <String>[];
    final repo = SettingsRepository(
        prefs, AuthInterceptor()..setCredentials('jwt', 'p1'), (_, json) {
      pushed.add(json);
      // Offline: the push fails, so the edit stays dirty.
      return Future<void>.error(StateError('offline'));
    });

    // Phone, airplane mode: subtitle size 40, saved locally, push fails.
    await repo.setSubtitleFontSize(40);
    await Future<void>.delayed(const Duration(milliseconds: 2000));
    expect(pushed, hasLength(1), reason: 'the phone does try to push its 40');
    expect(prefs.getBool(_dirtyKey), isTrue);

    // Meanwhile the tablet set 24 on the same profile: the server copy is
    // newer than the phone's offline edit.
    final serverJson = jsonEncode({
      'v': 1,
      'deviceSubtitles': {
        'tablet-1': {'fontSize': 24.0},
      },
      'updatedAt': DateTime.now().millisecondsSinceEpoch + 60000,
    });

    await repo.cacheProfilePrefsBlob('p1', serverJson);

    expect(pushed, hasLength(1),
        reason: 'the phone must not overwrite the tablet\'s newer value');
    // The needle has to name the field: the adopted blob carries the server's
    // own updatedAt, and a plain '40' also matches those digits (~7% of all
    // wall-clock stamps), which made this check fail on a correct adoption.
    expect(prefs.getString(_blobKey), isNot(contains('"fontSize":40')),
        reason: 'the stale local copy is not kept around to be re-pushed');
  });

  test('an un-pushed edit newer than the server copy is still retried',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(prefs, DeviceSession()..deviceId = 'phone-1');

    final pushed = <String>[];
    final repo = SettingsRepository(
        prefs, AuthInterceptor()..setCredentials('jwt', 'p1'), (_, json) {
      pushed.add(json);
      return Future<void>.error(StateError('offline'));
    });

    await repo.setSubtitleFontSize(40);
    await Future<void>.delayed(const Duration(milliseconds: 2000));

    // The server copy the phone last saw: older than the local edit.
    final serverJson = jsonEncode({
      'v': 1,
      'deviceSubtitles': {
        'phone-1': {'fontSize': 32.0},
      },
      'updatedAt': DateTime.now().millisecondsSinceEpoch - 60000,
    });

    await repo.cacheProfilePrefsBlob('p1', serverJson);
    await Future<void>.delayed(Duration.zero);

    expect(pushed, hasLength(2), reason: 'the pending edit is retried');
    expect(pushed.last, contains('"fontSize":40'));
  });

  test('copies without an updatedAt still retry the local edit', () async {
    SharedPreferences.setMockInitialValues({
      // A blob written by a build that did not stamp edits yet.
      _blobKey: '{"v":1,"deviceSubtitles":{"phone-1":{"fontSize":40.0}}}',
      _dirtyKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(prefs, DeviceSession()..deviceId = 'phone-1');

    final pushed = <String>[];
    final repo = SettingsRepository(
        prefs, AuthInterceptor()..setCredentials('jwt', 'p1'), (_, json) {
      pushed.add(json);
      return Future.value();
    });

    await repo.cacheProfilePrefsBlob(
        'p1', '{"v":1,"deviceSubtitles":{"tablet-1":{"fontSize":24.0}}}');
    await Future<void>.delayed(Duration.zero);

    expect(pushed, hasLength(1),
        reason: 'an unstamped local edit keeps the old retry behaviour');
    expect(pushed.single, contains('"fontSize":40'));
  });
}
