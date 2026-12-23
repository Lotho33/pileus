import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _dirtyKey = 'settings.profilePrefsBlob.dirty@p1';

/// A push that is still in flight must not clear the dirty flag set by a
/// newer edit: otherwise the next sync adopts the older server copy and the
/// latest choice is lost.
void main() {
  late SharedPreferences prefs;

  test('an in-flight push does not clear the dirty flag of a newer edit',
      () async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(prefs, DeviceSession()..deviceId = 'tv-1');

    final pushed = <String>[];
    final inFlight = <Completer<void>>[];
    final repo = SettingsRepository(
        prefs, AuthInterceptor()..setCredentials('jwt', 'p1'), (_, json) {
      pushed.add(json);
      final completer = Completer<void>();
      inFlight.add(completer);
      return completer.future;
    });

    // Edit A, then let the 600 ms debounce fire: A's push is in flight.
    await repo.setSubtitleFontSize(40);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(pushed.length, 1);

    // Edit B while A is still in the air.
    await repo.setSubtitleFontSize(50);
    expect(repo.getSubtitleFontSize(), 50);

    // A succeeds, then the app is closed (dispose kills B's pending timer).
    inFlight.removeAt(0).complete();
    await Future<void>.delayed(Duration.zero);
    repo.dispose();

    // Next sync adopts the server copy, which only ever saw A.
    await repo.cacheProfilePrefsBlob('p1', pushed.first);
    expect(repo.getSubtitleFontSize(), 50);
  });

  test('a successful push still clears the dirty flag when nothing changed',
      () async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(prefs, DeviceSession()..deviceId = 'tv-1');

    final pushed = <String>[];
    final inFlight = <Completer<void>>[];
    final repo = SettingsRepository(
        prefs, AuthInterceptor()..setCredentials('jwt', 'p1'), (_, json) {
      pushed.add(json);
      final completer = Completer<void>();
      inFlight.add(completer);
      return completer.future;
    });

    await repo.setSubtitleFontSize(40);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(prefs.getBool(_dirtyKey), isTrue);

    inFlight.removeAt(0).complete();
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getBool(_dirtyKey), isNull);
  });
}
