import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The "Animazioni (BETA)" default: off on a TV build (the TV animations are
/// not finished yet), on everywhere else, and stored per device.
void main() {
  late bool savedTv;

  setUp(() => savedTv = tvUi);
  // Module-level global, like the startup code that sets it.
  tearDown(() => tvUi = savedTv);

  Future<SettingsRepository> newRepo() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    return SettingsRepository(prefs,
        AuthInterceptor()..setCredentials('jwt', 'p1'), (_, __) async {});
  }

  test('phone, desktop and web start with the animations on', () async {
    tvUi = false;
    expect((await newRepo()).getUiAnimations(), isTrue);
  });

  test('a TV build starts with them off', () async {
    tvUi = true;
    expect((await newRepo()).getUiAnimations(), isFalse);
  });

  test('the stored choice beats the build default both ways', () async {
    // A TV owner who wants them back.
    SharedPreferences.setMockInitialValues({'settings.uiAnimations': true});
    final prefs = await SharedPreferences.getInstance();
    tvUi = true;
    expect(
        SettingsRepository(
                prefs,
                AuthInterceptor()..setCredentials('jwt', 'p1'),
                (_, __) async {})
            .getUiAnimations(),
        isTrue);

    // And a phone that turns them off.
    SharedPreferences.setMockInitialValues({'settings.uiAnimations': false});
    final phonePrefs = await SharedPreferences.getInstance();
    tvUi = false;
    expect(
        SettingsRepository(
                phonePrefs,
                AuthInterceptor()..setCredentials('jwt', 'p1'),
                (_, __) async {})
            .getUiAnimations(),
        isFalse);
  });

  test(
      'the choice is stored per device, not per profile, and survives a restart',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tvUi = false;
    final repo = SettingsRepository(prefs,
        AuthInterceptor()..setCredentials('jwt', 'p1'), (_, __) async {});

    await repo.setUiAnimations(false);
    // No profile suffix on the key: it is this box's setting, not p1's.
    expect(prefs.getBool('settings.uiAnimations'), isFalse);
    expect(prefs.getKeys().where((k) => k.contains('@')).toList(), isEmpty);

    // Next launch: same store, new repository, still off.
    final restarted = SettingsRepository(await SharedPreferences.getInstance(),
        AuthInterceptor()..setCredentials('jwt', 'p1'), (_, __) async {});
    expect(restarted.getUiAnimations(), isFalse);

    // Turning them back on persists too.
    await restarted.setUiAnimations(true);
    expect(restarted.getUiAnimations(), isTrue);
  });
}
