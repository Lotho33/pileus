// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/data/plugin_prefs.dart';
import 'package:pileus/features/media/presentation/plugin_settings_screen.dart';
import 'package:pileus/features/settings/data/profile_prefs.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Impostazioni → Plugin con il server irraggiungibile: `listAllPlugins()`
/// fallisce, `_rows` resta vuoto, ma la pagina resta usabile. Un OK sul toggle
/// «Mostra nella home» scriveva comunque la configurazione dei caroselli
/// derivata da quella lista vuota, e `withCatalogPrefs` (che su `isEmpty`
/// rimuove la voce) cancellava ordine e caroselli nascosti già salvati sul
/// server — perdita permanente dei dati, sincronizzata fra i dispositivi.
class _UnreachableServerClient implements MediaGrpcClient {
  @override
  Future<PluginListResponse> listPlugins() async =>
      throw const GrpcError.unavailable();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences sp;
  late SettingsRepository settings;
  late PluginBloc bloc;

  const saved = PluginPrefs(
    hiddenPlugins: {'p1'},
    catalogs: {
      'p1': PluginCatalogPrefs(order: ['c3', 'c1', 'c2'], hidden: {'c3'}),
    },
  );

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues(const {});
    sp = await SharedPreferences.getInstance();
    final auth = AuthInterceptor()..setCredentials('jwt', 'p1');
    settings = SettingsRepository(sp, auth, (_, __) async {});
    await settings.cacheProfilePrefsBlob(
      'p1',
      const ProfilePrefs(pluginOrder: ['p1'], pluginPrefs: saved).toJson(),
    );
    final repo = MediaRepository(sp, auth);
    bloc = PluginBloc(repo);
    getIt.registerSingleton<SharedPreferences>(sp);
    getIt.registerSingleton<MediaGrpcClient>(_UnreachableServerClient());
    getIt.registerSingleton<SettingsRepository>(settings);
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerSingleton<PluginBloc>(bloc);
  });

  tearDown(() async {
    await bloc.close();
    await getIt.reset();
  });

  testWidgets(
      'TV: OK su «Mostra nella home» con la lista non caricata non cancella '
      'ordine e caroselli nascosti del plugin salvati sul server', (t) async {
    await t.pumpWidget(const MaterialApp(
      home: PluginSettingsScreen(pluginId: 'p1', pluginName: 'Plugin 1'),
    ));
    // _load() fallisce: nessun carosello in lista, pagina comunque usabile.
    await t.pump();
    await t.pump();

    await t.tap(find.text('Mostra nella home'));
    // Fa scattare il debounce da 350 ms e la scrittura.
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();

    final after = settings.getPluginPrefs();
    expect(after.catalogs.containsKey('p1'), isTrue,
        reason: 'la voce del plugin è stata cancellata dal blob delle prefs');
    expect(after.catalogPrefs('p1').order, const ['c3', 'c1', 'c2']);
    expect(after.catalogPrefs('p1').hidden, const {'c3'});

    // E dentro il blob realmente persistito (ciò che va al server).
    final blob = sp.getString('settings.profilePrefsBlob@p1') ?? '';
    expect(blob, contains('"c3"'),
        reason: 'il blob salvato non contiene più i caroselli del plugin');

    // Far scadere il push debounced del blob, altrimenti il timer resta
    // appeso a fine test.
    await t.pump(const Duration(seconds: 1));
  });
}
