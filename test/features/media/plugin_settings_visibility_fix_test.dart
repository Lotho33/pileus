// Regression test for the reported problem on the per-plugin settings page:
// `_load()` reads the plugin list AND the stored prefs inside the same try
// block, so a failed `listAllPlugins()` (transient server error) leaves
// `_rows` empty and `_pluginVisible` at its `true` default. The page then
//   (a) shows «Mostra nella home» ON for a plugin that is actually hidden —
//       pressing OK writes hidden:true, i.e. hides it further instead of
//       showing it (the action does the opposite of what was asked), and
//   (b) says «Questo plugin non ha caroselli.» for a plugin that has three,
//       because "not loaded" and "has none" are the same empty list.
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
import 'package:pileus/shared/widgets/settings/settings_toggle_row.dart';

/// Scripted repository — same "implements + noSuchMethod" idiom as
/// search_screen_retry_fix_test.dart's. [listFails] is the transient server
/// error; [stored] is what the profile has saved.
class _FakeRepo implements MediaRepository {
  PluginPrefs stored;
  final List<PluginPrefs> saved = [];
  bool listFails = true;
  List<PluginInfo> plugins = const [];
  int listCalls = 0;

  _FakeRepo(this.stored);

  @override
  Future<List<PluginInfo>> listAllPlugins() async {
    listCalls++;
    if (listFails) throw const GrpcError.unavailable('server down');
    return plugins;
  }

  // The page also fetches the plugin's own settings; this fixture is about
  // the carousels, so answer that RPC instead of letting it fail (which now
  // renders its own «Riprova» in the configuration section).
  @override
  Future<List<PluginSettingField>> getPluginSettings(
          String pluginId, String profileId) async =>
      const [];

  @override
  Future<PluginPrefs> loadPluginPrefs() async => stored;

  @override
  Future<void> savePluginPrefs(PluginPrefs prefs) async => saved.add(prefs);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The screen fires a forced home refresh on dispose. Letting a real bloc
/// handle it here would run the fake repo's failing listPlugins() and leave
/// the bloc's offline-retry timer pending at the end of the test.
class _SilentPluginBloc extends PluginBloc {
  _SilentPluginBloc(super.repo);

  @override
  void add(PluginEvent event) {}
}

PluginInfo _pluginWith({required List<CatalogDef> catalogs}) => PluginInfo(
      pluginId: 'p1',
      name: 'Plugin 1',
      reachable: true,
      catalogs: catalogs,
    );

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
  // _load() fires in initState: a couple of frames let its futures resolve.
  // The 400 ms pump finishes the route's slide-in transition — until it is
  // over the pushed page still sits half outside the viewport, so nothing on
  // it can be tapped. No pumpAndSettle: the loading spinner runs a
  // Timer.periodic and would never settle.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

bool _toggleValue(WidgetTester tester) =>
    tester.widget<SettingsToggleRow>(find.byType(SettingsToggleRow)).value;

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
      'TV: il toggle mostra lo stato vero (nascosto) anche con la lista non caricata',
      (tester) async {
    repo.stored = const PluginPrefs(hiddenPlugins: {'p1'});
    await _pumpScreen(tester);

    expect(repo.stored.isPluginHidden('p1'), isTrue);
    expect(_toggleValue(tester), isFalse);
  });

  testWidgets('TV: premere OK sul toggle di un plugin nascosto lo mostra',
      (tester) async {
    repo.stored = const PluginPrefs(hiddenPlugins: {'p1'});
    await _pumpScreen(tester);

    await tester.tap(find.byType(Switch));
    // The write is debounced by 350 ms.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(repo.saved, isNotEmpty);
    expect(repo.saved.last.isPluginHidden('p1'), isFalse);
  });

  testWidgets(
      'TV: con la lista non caricata la pagina non dice «non ha caroselli»',
      (tester) async {
    // Plugin visible, so the Caroselli section renders.
    repo.stored = const PluginPrefs();
    await _pumpScreen(tester);

    expect(find.text('Questo plugin non ha caroselli.'), findsNothing);
    expect(find.text('Riprova'), findsOneWidget);
  });

  testWidgets('TV: «Riprova» ricarica la lista e mostra i 3 caroselli',
      (tester) async {
    repo.stored = const PluginPrefs();
    await _pumpScreen(tester);
    expect(find.text('Riprova'), findsOneWidget);

    repo.listFails = false;
    repo.plugins = [
      _pluginWith(catalogs: [
        CatalogDef(id: 'c1', name: 'Novità'),
        CatalogDef(id: 'c2', name: 'Più visti'),
        CatalogDef(id: 'c3', name: 'In programmazione'),
      ])
    ];
    await tester.tap(find.text('Riprova'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Questo plugin non ha caroselli.'), findsNothing);
    expect(find.text('Novità'), findsOneWidget);
    expect(find.text('Più visti'), findsOneWidget);
    expect(find.text('In programmazione'), findsOneWidget);
  });

  testWidgets('TV: un plugin davvero senza caroselli continua a dirlo',
      (tester) async {
    repo.stored = const PluginPrefs();
    repo.listFails = false;
    repo.plugins = [_pluginWith(catalogs: const [])];
    await _pumpScreen(tester);

    expect(find.text('Questo plugin non ha caroselli.'), findsOneWidget);
    expect(find.text('Riprova'), findsNothing);
  });

  testWidgets(
      'Telefono: con la lista non caricata la pagina non dice «non ha caroselli»',
      (tester) async {
    tvUi = false;
    repo.stored = const PluginPrefs();
    await _pumpScreen(tester);

    expect(find.text('Questo plugin non ha caroselli.'), findsNothing);
    expect(find.text('Riprova'), findsOneWidget);
  });
}
