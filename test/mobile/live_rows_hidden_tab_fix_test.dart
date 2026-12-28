// Regression (home mobile / LiveRowsRefresher): le schede del shell mobile
// stanno tutte dentro un `IndexedStack` sotto una sola route, quindi con la
// home fuori scheda restano vere tutte le guarde di `_tick` (`mounted`,
// `isBackgrounded`, `ModalRoute.of(ctx).isCurrent`) e il refresher continuava
// a mandare `RefreshCatalogEvent` ogni 60 s: `DiscoveryBloc._revalidate` lo
// traduce in `getCatalog(forceRefresh: true)`, una richiesta gRPC che il
// server ri-walka a monte, per una riga che nessuno sta guardando.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogItem,
        CatalogResponse,
        DetailsResponse,
        PluginInfo,
        SearchFilter,
        SearchFiltersResponse;
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Registro le chiamate con `forceRefresh`: sono solo quelle del refresher
/// (le letture iniziali dei cataloghi non lo passano).
class _FakeRepo implements MediaRepository {
  final List<String> forced = [];
  int liveLoads = 0;

  // La stessa istanza a ogni poll del PluginBloc: un `PluginInfo` diverso a
  // ogni 30 s ri-armsa il timer del refresher (`didUpdateWidget` → `watch`)
  // e il conteggio dei tick non direbbe più niente.
  late final List<PluginInfo> plugins = [
    PluginInfo(
      pluginId: 'iptv',
      name: 'IPTV',
      isReady: true,
      catalogs: [
        CatalogDef(id: 'live', name: 'Dirette', type: 'live'),
        CatalogDef(id: 'film', name: 'Film'),
      ],
    ),
  ];

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    if (catalogId == 'live' && page == 1) {
      if (forceRefresh) {
        forced.add(catalogId);
      } else {
        liveLoads++;
      }
    }
    return (
      catalog: CatalogResponse(
        items: [
          CatalogItem(id: 'i_$catalogId', title: 'Item $catalogId'),
        ],
        hasMore: false,
      ),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse();

  @override
  Future<List<PluginInfo>> listPlugins() async => plugins;

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => null;

  @override
  Future<Never> getMyList() => throw StateError('no my list');

  @override
  Future<SearchFiltersResponse> getSearchFilters(String pluginId) async =>
      SearchFiltersResponse(filters: [SearchFilter(id: 'genre')]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    getIt.registerLazySingleton<ActivePluginController>(
        ActivePluginController.new);
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  /// L'`IndexedStack` del shell (`mobile_shell.dart`): la home all'index 0,
  /// le altre schede al suo fianco. `tab` decide quale è mostrata e viene
  /// passato alla home come `visible`.
  Future<void> mount(WidgetTester tester, ValueNotifier<int> tab) async {
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (_, __) => ValueListenableBuilder<int>(
          valueListenable: tab,
          builder: (_, t, __) => Scaffold(
            body: IndexedStack(
              index: t,
              children: [
                MobileHomeScreen(visible: t == 0),
                const Text('Cerca'),
              ],
            ),
          ),
        ),
      ),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // PluginsLoaded → la pagina plugin monta le righe. Niente pumpAndSettle:
    // la home ha animazioni che non si fermano mai.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> minutes(WidgetTester tester, int n) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(minutes: 1));
    }
  }

  // Il poll di PluginBloc (30 s) resta pendito: chiuderlo dentro il corpo del
  // test, non in tearDown — l'invariante sui timer gira prima dei tearDown.
  void stopPoll() => getIt<PluginBloc>().close();

  testWidgets('home visibile: una richiesta forceRefresh al minuto',
      (tester) async {
    final tab = ValueNotifier(0);
    await mount(tester, tab);

    repo.forced.clear();
    await minutes(tester, 5);
    expect(repo.forced, ['live', 'live', 'live', 'live', 'live'],
        reason: 'con la home a schermo il refresher deve girare: è il '
            'baseline che misura la correzione');
    stopPoll();
  });

  testWidgets('home fuori scheda: nessun forceRefresh, la home resta montata',
      (tester) async {
    final tab = ValueNotifier(0);
    await mount(tester, tab);

    tab.value = 1;
    await tester.pump();
    // Fuori scheda la home non è dipinta (l'IndexedStack la esclude dai
    // figli "on stage") ma resta nell'albero: il finder con skipOffstage
    // non la vede, quello completo sì.
    expect(find.byType(MobileHomeScreen, skipOffstage: false), findsOneWidget,
        reason: 'la home è ancora montata: è il caso che la correzione '
            'deve fermare');
    expect(repo.liveLoads, greaterThanOrEqualTo(1),
        reason: 'la riga live ha comunque caricato la sua prima pagina');

    repo.forced.clear();
    await minutes(tester, 5);
    expect(repo.forced, isEmpty,
        reason: '5 minuti su un\'altra scheda: il refresher non deve '
            'ri-walkare il plugin a monte');

    // Tornando alla home il refresher riparte: la guardia non lo ha spento.
    tab.value = 0;
    await tester.pump();
    repo.forced.clear();
    await minutes(tester, 5);
    expect(repo.forced, ['live', 'live', 'live', 'live', 'live'],
        reason: 'tornata visibile la home deve aggiornare le righe live');
    stopPoll();
  });
}