// Regression test for the reported problem on the per-plugin settings page:
// `_loadFields()` swallows a failed GetPluginSettings with
// `fields = const []`, so the page cannot tell "the plugin has no settings"
// from "the server did not answer" and shows «Questo plugin non ha
// impostazioni per il profilo.» — a definitive "nothing to configure" for a
// plugin that may well have the API-key field the user is looking for. The
// very same screen already treats the identical failure of the carousel list
// as an error with «Riprova» (_catalogsLoaded / _catalogsLoadFailed()).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogDef, PluginInfo, PluginSettingField;
import 'package:pileus/core/perf_profile.dart' show tvUi;
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_event.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/data/plugin_prefs.dart';
import 'package:pileus/features/media/presentation/plugin_settings_screen.dart';

/// Scripted repository — same "implements + noSuchMethod" idiom as
/// plugin_settings_visibility_fix_test.dart's. [settingsFails] is the failed
/// GetPluginSettings; the catalog list and the prefs answer normally, so only
/// the configuration section is in error.
class _FakeRepo implements MediaRepository {
  PluginPrefs stored;
  bool settingsFails = true;
  List<PluginSettingField> fields = [];
  int settingsCalls = 0;

  _FakeRepo(this.stored);

  @override
  Future<List<PluginSettingField>> getPluginSettings(
      String pluginId, String profileId) async {
    settingsCalls++;
    if (settingsFails) throw const GrpcError.unavailable('plugin down');
    return fields;
  }

  @override
  Future<List<PluginInfo>> listAllPlugins() async => [
        PluginInfo(
          pluginId: 'p1',
          name: 'Plugin 1',
          reachable: true,
          catalogs: [CatalogDef(id: 'c1', name: 'Novità')],
        ),
      ];

  @override
  Future<PluginPrefs> loadPluginPrefs() async => stored;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The screen fires a forced home refresh on dispose. Letting a real bloc
/// handle it here would run the fake repo and leave timers pending.
class _SilentPluginBloc extends PluginBloc {
  _SilentPluginBloc(super.repo);

  @override
  void add(PluginEvent event) {}
}

const _noSettingsCaption = 'Questo plugin non ha impostazioni per il profilo.';

/// The page pushed under GoRouter, exactly as the app routes it, so that
/// `context.pop()` has a route below it. No pumpAndSettle past the pump: the
/// loading spinner runs a Timer.periodic and would never settle.
Future<void> _pumpScreen(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
          path: '/',
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('root')))),
      GoRoute(
          path: '/plugin',
          builder: (_, __) => const PluginSettingsScreen(
              pluginId: 'p1', pluginName: 'Plugin 1')),
    ],
  );
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  router.push('/plugin');
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;
  final previousTvUi = tvUi;

  setUp(() async {
    await getIt.reset();
    repo = _FakeRepo(const PluginPrefs());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => _SilentPluginBloc(repo));
    tvUi = true;
  });

  tearDown(() async {
    tvUi = previousTvUi;
    await getIt.reset();
  });

  testWidgets(
      'Telefono: un GetPluginSettings che fallisce non dice «non ha impostazioni»',
      (tester) async {
    tvUi = false;
    await _pumpScreen(tester);

    expect(find.text(_noSettingsCaption), findsNothing);
    expect(find.text('Riprova'), findsOneWidget);
    expect(find.text('Caroselli non caricati'), findsNothing);
  });

  testWidgets(
      'TV: un GetPluginSettings che fallisce non dice «non ha impostazioni»',
      (tester) async {
    await _pumpScreen(tester);

    expect(find.text(_noSettingsCaption), findsNothing);
    expect(find.text('Riprova'), findsOneWidget);
  });

  testWidgets('TV: «Riprova» ritenta e mostra il campo', (tester) async {
    await _pumpScreen(tester);
    expect(find.text('Riprova'), findsOneWidget);

    repo.settingsFails = false;
    repo.fields = [
      PluginSettingField(id: 'api_key', label: 'Chiave API', type: 'password'),
    ];
    await tester.tap(find.text('Riprova'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Chiave API'), findsOneWidget);
    expect(find.text('Riprova'), findsNothing);
    expect(find.text(_noSettingsCaption), findsNothing);
  });

  testWidgets('Telefono: un plugin davvero senza impostazioni continua a dirlo',
      (tester) async {
    tvUi = false;
    repo.settingsFails = false;
    repo.fields = [];
    await _pumpScreen(tester);

    expect(find.text(_noSettingsCaption), findsOneWidget);
    expect(find.text('Riprova'), findsNothing);
  });

  testWidgets('Telefono: con il server che risponde il campo si vede',
      (tester) async {
    tvUi = false;
    repo.settingsFails = false;
    repo.fields = [
      PluginSettingField(id: 'api_key', label: 'Chiave API', type: 'password'),
    ];
    await _pumpScreen(tester);

    expect(find.text('Chiave API'), findsOneWidget);
    expect(find.text(_noSettingsCaption), findsNothing);
    expect(find.text('Riprova'), findsNothing);
  });
}
