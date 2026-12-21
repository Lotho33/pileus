import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/settings/data/profile_prefs.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _blobKey = 'settings.profilePrefsBlob@p1';

/// A server blob whose only top-level key is one this build doesn't know must
/// be treated as "something is on the server", not as "nothing yet": the
/// one-time migration from the legacy `settings.subtitle*@p1` keys would
/// otherwise push over it and destroy that block for every device.
void main() {
  late SharedPreferences prefs;
  late List<String> pushed;
  late SettingsRepository repo;

  Future<void> repoWithLegacySubtitle(double fontSize) async {
    SharedPreferences.setMockInitialValues({
      'settings.subtitleFontSize@p1': fontSize,
    });
    prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(prefs, DeviceSession()..deviceId = 'tv-1');
    pushed = [];
    repo = SettingsRepository(
        prefs,
        AuthInterceptor()..setCredentials('jwt', 'p1'),
        (_, json) async => pushed.add(json));
  }

  test('a blob holding only an unrecognised block is not empty', () {
    final p = ProfilePrefs.fromJson('{"v":1,"audio":{"volume":80}}');
    expect(p.isEmpty, isFalse);
    expect(p.toJson(), contains('audio'), reason: 'toJson does keep it');
  });

  test('syncing such a blob neither migrates over it nor drops it', () async {
    await repoWithLegacySubtitle(30.0);
    await repo.cacheProfilePrefsBlob('p1', '{"v":1,"audio":{"volume":80}}');
    await Future<void>.delayed(Duration.zero);
    expect(pushed, isEmpty,
        reason: 'the server blob is not absent, so there is nothing to seed');
    final cached = ProfilePrefs.fromJson(prefs.getString(_blobKey)!);
    expect(cached.toJson(), contains('audio'));
    expect(cached.isEmpty, isFalse);
  });

  test('a genuinely absent server blob is still seeded from the legacy keys',
      () async {
    await repoWithLegacySubtitle(30.0);
    await repo.cacheProfilePrefsBlob('p1', '');
    await Future<void>.delayed(Duration.zero);
    expect(pushed, hasLength(1));
    expect(pushed.single, contains('subtitles'));
  });
}
