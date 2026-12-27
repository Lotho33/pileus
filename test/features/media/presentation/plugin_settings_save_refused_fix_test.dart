// Regression test for the reported problem on the per-plugin settings page:
// `_saveField()` awaits `_repo.savePluginSetting(...)` and throws the returned
// `bool` away, so a server that refuses the write with `ok = false` (no gRPC
// error) leaves the page exactly as it was — «Salvataggio non riuscito.» only
// fires from the `catch`. The user then retries forever believing the value
// was recorded. The same screen already branches on `r.ok` for
// triggerRefresh (`_refreshNow`).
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
/// plugin_settings_fields_error_fix_test.dart's. [saveRefused] makes the
/// write answer `ok = false` instead of raising; [saveThrows] makes it fail
/// as a gRPC error instead. The stored bool never changes, so a reload after
/// a refused write always shows the old value.
class _FakeRepo implements MediaRepository {
  bool saveRefused = false;
  bool saveThrows = false;
  int saveCalls = 0;
  List<PluginSettingField> fields = [];

  @override
  Future<List<PluginSettingField>> getPluginSettings(
          String pluginId, String profileId) async =>
      fields;

  @override
  Future<bool> savePluginSetting(
      String pluginId, String profileId, String key, String value) async {
    saveCalls++;
    if (saveThrows) throw const GrpcError.unavailable('plugin down');
    return !saveRefused;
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
  Future<PluginPrefs> loadPluginPrefs() async => const PluginPrefs();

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

const _refusedNote = 'Salvataggio non riuscito.';

/// The page pushed under GoRouter, exactly as the app routes it. No
/// pumpAndSettle past the pump: the loading spinner runs a Timer.periodic and
/// would never settle.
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
    repo = _FakeRepo();
    repo.fields = [
      PluginSettingField(
          id: 'enabled', label: 'Attivo', type: 'bool', currentValue: 'false'),
    ];
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => _SilentPluginBloc(repo));
    tvUi = true;
  });

  tearDown(() async {
    tvUi = previousTvUi;
    await getIt.reset();
  });

  testWidgets(
      'Telefono: un salvataggio rifiutato dal server (ok=false) mostra un errore',
      (tester) async {
    tvUi = false;
    repo.saveRefused = true;
    await _pumpScreen(tester);

    expect(find.text('No'), findsOneWidget);
    await tester.tap(find.text('Attivo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(repo.saveCalls, 1);
    expect(find.text(_refusedNote), findsOneWidget);
    // The value the user believes he saved is not there.
    expect(find.text('Sì'), findsNothing);
    expect(find.text('No'), findsOneWidget);
  });

  testWidgets(
      'TV: un salvataggio rifiutato dal server (ok=false) mostra un errore',
      (tester) async {
    repo.saveRefused = true;
    await _pumpScreen(tester);

    await tester.tap(find.text('Attivo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(repo.saveCalls, 1);
    expect(find.text(_refusedNote), findsOneWidget);
    expect(find.text('Sì'), findsNothing);
  });

  testWidgets('Controllo: lo stesso rifiuto lanciato come errore gRPC',
      (tester) async {
    tvUi = false;
    repo.saveThrows = true;
    await _pumpScreen(tester);

    await tester.tap(find.text('Attivo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(find.text(_refusedNote), findsOneWidget);
  });

  testWidgets('Un salvataggio accettato non mostra nessun errore',
      (tester) async {
    tvUi = false;
    await _pumpScreen(tester);

    await tester.tap(find.text('Attivo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(repo.saveCalls, 1);
    expect(find.text(_refusedNote), findsNothing);
  });
}
