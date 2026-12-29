// Regression (desktop home): «il desktop non dice mai al LiveRowsRefresher
// che il pane home è nascosto». DesktopShell tiene tutti i panhi montati in
// un `IndexedStack` (cambiare sezione cambia solo `index`), e le due porte di
// `LiveRowsRefresher._tick` — AppLifecycleReactor.isBackgrounded e
// ModalRoute.of(ctx).isCurrent — non vedono l'indice dell'IndexedStack: da
// dentro il pane home nascosto la route resta «current» e l'app non è in
// background. Risultato: `getCatalog(forceRefresh: true)` (la chiamata che
// salta la cache del server) su ogni catalogo `live` ogni 60 s per tutta la
// sessione, anche mentre l'utente sta su «Cerca» / «La mia lista» /
// «Impostazioni».
//
// Sul mobile il wiring c'è (mobile_home_screen.dart: _PluginContent.visible →
// _liveRefresher.setVisible), e DesktopSearchScreen ha lo stesso meccanismo
// con `_filtersLoader.setVisible`; DesktopHomeScreen era il buco.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart' show AuthGrpcClient;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogResponse,
        PluginInfo,
        SearchFilter,
        SearchFiltersResponse;
import 'package:pileus/desktop/desktop_shell.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/data/auth_repository.dart'
    show AuthRepository;
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart'
    show ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';

/// Conteggia solo `getCatalog` (per il conto delle forceRefresh) e le chiamate
/// che la shell fa all'apertura; il resto non serve ed è meglio che non
/// arrivi al client.
class _FakeRepo implements MediaRepository {
  final List<(String, bool)> catalogCalls = [];

  int forced(String catalogId) =>
      catalogCalls.where((c) => c.$1 == catalogId && c.$2).length;

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    catalogCalls.add((catalogId, forceRefresh));
    // Items vuoti: nessuna card montata, nessuna immagine di rete in un
    // widget test. Lo stato resta comunque DiscoveryLoaded con currentPage 1,
    // la condizione perché RefreshCatalogEvent non venga scartato.
    return (
      catalog: CatalogResponse(items: const [], hasMore: false),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<List<PluginInfo>> listPlugins() async => [_plugin()];

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => null;

  @override
  Future<Never> getMyList() =>
      throw const GrpcError.unimplemented('no my list');

  @override
  Future<SearchFiltersResponse> getSearchFilters(String pluginId) async =>
      SearchFiltersResponse(filters: [SearchFilter(id: 'genre')]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PluginInfo _plugin() => PluginInfo(
      pluginId: 'p0',
      name: 'Plugin 0',
      isReady: true,
      catalogs: [
        // disableHeroBackground: nessun hero (nessun RPC extra), e su un
        // plugin «live» l'hero non c'è comunque.
        CatalogDef(
            id: 'live1',
            name: 'Live',
            type: 'live',
            disableHeroBackground: true),
        CatalogDef(id: 'ok', name: 'Catalogo ok', disableHeroBackground: true),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor();
    repo = _FakeRepo();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    getIt.registerSingleton<MediaRepository>(repo);
    // L'IndexedStack della shell monta anche il pane Impostazioni, che si
    // serve di AuthBloc/SettingsRepository/ProfileManagementCubit: tutti
    // registrati (nessun RPC esce, il canale non viene mai usato).
    final authRepo = AuthRepository(
        prefs,
        AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
        interceptor);
    getIt.registerLazySingleton<AuthRepository>(() => authRepo);
    getIt.registerLazySingleton<AuthBloc>(() => AuthBloc(authRepo));
    getIt.registerLazySingleton<SettingsRepository>(
        () => SettingsRepository(prefs, interceptor, (_, __) async {}));
    getIt.registerFactory<ProfileManagementCubit>(ProfileManagementCubit.new);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
  });

  tearDown(() async {
    for (final bloc in [
      if (getIt.isRegistered<PluginBloc>() && !getIt<PluginBloc>().isClosed)
        getIt<PluginBloc>(),
      if (getIt.isRegistered<AuthBloc>()) getIt<AuthBloc>(),
    ]) {
      await bloc.close();
    }
    getIt.reset();
  });

  // La rail è etichettata a >=1000px (ResponsiveBuilder: Breakpoint.expanded).
  Future<void> mountShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const DesktopShell()),
    ]);
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
        value: getIt<AuthBloc>(),
        child: MaterialApp.router(routerConfig: router)));
    // Niente pumpAndSettle: la shell ha animazioni che non si fermano mai.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  // LiveRowsRefresher.every = 1 minuto: 5 pump da 60 s = 5 minuti.
  Future<int> fiveMinutes(WidgetTester tester) async {
    final before = repo.forced('live1');
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 60));
      await tester.pump();
    }
    return repo.forced('live1') - before;
  }

  // Altrimenti restano penditi i Timer.periodic (le righe live del refresher
  // e il poll da 30 s del PluginBloc) e flutter_test segnala «A Timer is
  // still pending»: il tearDown chiude i bloc, ma l'invariante gira prima.
  // close() del PluginBloc con l'albero ancora montato: dopo l'unmount il suo
  // future non risale dentro il FakeAsync del test.
  Future<void> unmount(WidgetTester tester) async {
    // runAsync: il future di close() non risale dentro il FakeAsync del test.
    await tester.runAsync(() => getIt<PluginBloc>().close());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  testWidgets('con la home in primo piano le righe live si riscaricano',
      (tester) async {
    await mountShell(tester);

    expect(await fiveMinutes(tester), greaterThanOrEqualTo(5),
        reason: 'il refresher non è mai armato: il test non misura nulla');
    await unmount(tester);
  });

  testWidgets(
      'con la sezione non-home aperta (pane home montato ma non visibile) '
      'il refresher tace', (tester) async {
    await mountShell(tester);

    await tester.tap(find.text('Cerca').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(await fiveMinutes(tester), 0,
        reason: 'il pane home resta montato sotto l\'IndexedStack e il '
            'LiveRowsRefresher chiama getCatalog(forceRefresh: true) ogni '
            '60 s anche se nessuno sta guardando la home');
    await unmount(tester);
  });
}