import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/data/plugin_prefs.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The old local-only rows (plugin visibility/catalogs, plugin order) are
// copied into the synced ProfilePrefs once. They used to be copied again
// whenever the synced value was empty, so un-hiding the last hidden plugin
// brought it back as hidden at the next load.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String legacyRow(String endpoint, String json) => jsonEncode({
        'screenEndpoint': endpoint,
        'jsonLayoutStructure': json,
        'cachedAtTimestamp': 0,
      });

  late MediaRepository repo;
  late SettingsRepository settings;

  Future<void> build(Map<String, Object> initial) async {
    SharedPreferences.setMockInitialValues(initial);
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor();
    settings = SettingsRepository(prefs, interceptor, (_, __) async {});
    getIt.registerSingleton<SettingsRepository>(settings);
    repo = MediaRepository(prefs, interceptor);
  }

  tearDown(() async => getIt.reset());

  test('un-hiding the last hidden plugin does not bring the old row back',
      () async {
    await build({
      'layoutcache:__plugin_prefs__': legacyRow('__plugin_prefs__',
          const PluginPrefs(hiddenPlugins: {'jellyfin'}).encode()),
    });

    // First load: the old row is migrated.
    expect((await repo.loadPluginPrefs()).isPluginHidden('jellyfin'), isTrue);

    // The user shows the plugin again: nothing else is customised, so the
    // synced prefs are empty.
    final cur = await repo.loadPluginPrefs();
    await repo.savePluginPrefs(cur.withPluginHidden('jellyfin', false));

    // Next loads (a plugin update or a crash re-lists the plugins).
    expect((await repo.loadPluginPrefs()).isPluginHidden('jellyfin'), isFalse);
    expect((await repo.loadPluginPrefs()).isEmpty, isTrue);
  });

  test('a device that migrated before the fix stops re-migrating', () async {
    // Synced prefs already hold the migrated value; the old row is still on
    // the device.
    await build({
      'layoutcache:__plugin_prefs__': legacyRow('__plugin_prefs__',
          const PluginPrefs(hiddenPlugins: {'jellyfin'}).encode()),
    });
    await settings
        .setPluginPrefs(const PluginPrefs(hiddenPlugins: {'jellyfin'}));
    await repo.loadPluginPrefs(); // marks the migration as done

    await repo.savePluginPrefs(const PluginPrefs());
    expect((await repo.loadPluginPrefs()).isEmpty, isTrue);
  });

  test('plugin order: migrated once, a cleared order stays cleared', () async {
    await build({
      'layoutcache:__plugin_order__': legacyRow(
          '__plugin_order__', jsonEncode(['vix.movie', 'jellyfin'])),
    });
    expect(await repo.loadPluginOrder(), ['vix.movie', 'jellyfin']);
    await repo.savePluginOrder(const []);
    expect(await repo.loadPluginOrder(), isEmpty);
  });
}
