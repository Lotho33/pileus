import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/settings/data/profile_prefs.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _blobKey = 'settings.profilePrefsBlob@p1';

/// An empty server blob is read as "the profile has no prefs yet", which is
/// only true for a profile that never had any: a server reset or a restore
/// from an older backup brings back an empty preferences_json for a profile
/// this device already customised. Adopting it must not write '{}' over the
/// local copy — the plugin order, the hidden plugins and the preferred
/// language live only in that blob and would be dropped with no error shown.
void main() {
  late SharedPreferences prefs;
  late List<String> pushed;
  late SettingsRepository repo;

  // A blob this device picked up from the server (so no local legacy
  // `settings.subtitle*@p1` key backs it up), then successfully pushed.
  const customised = '{"v":1,'
      '"plugins":{"order":["plugins","home"],"hiddenPlugins":["addons"]},'
      '"playback":{"language":"original"},'
      '"deviceSubtitles":{"tv-1":{"fontSize":48.0}}}';

  Future<void> repoWithCustomisedProfile() async {
    SharedPreferences.setMockInitialValues({_blobKey: customised});
    prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(prefs, DeviceSession()..deviceId = 'tv-1');
    pushed = [];
    repo = SettingsRepository(
        prefs,
        AuthInterceptor()..setCredentials('jwt', 'p1'),
        (_, json) async => pushed.add(json));
  }

  test('an empty server blob does not wipe the local customisation', () async {
    await repoWithCustomisedProfile();
    await repo.cacheProfilePrefsBlob('p1', '');

    expect(repo.getPluginOrder(), ['plugins', 'home']);
    expect(repo.getPluginPrefs().isPluginHidden('addons'), isTrue);
    expect(repo.getPreferredLanguage(), 'original');
    expect(repo.getSubtitleFontSize(), 48.0);
    expect(prefs.getString(_blobKey), isNot('{}'));
  });

  test('the copy the server lost is pushed back to it', () async {
    await repoWithCustomisedProfile();
    await repo.cacheProfilePrefsBlob('p1', '');
    await Future<void>.delayed(Duration.zero);

    expect(pushed, hasLength(1),
        reason: 'the profile regains the prefs the server lost');
    final sent = ProfilePrefs.fromJson(pushed.single);
    expect(sent.pluginOrder, ['plugins', 'home']);
    expect(sent.preferredLanguage, 'original');
    expect(sent.subtitlesFor('tv-1')['fontSize'], 48.0);
  });
}
