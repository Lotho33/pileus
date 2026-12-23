// Regression (TV cold start): la home montava TUTTE le pagine plugin dentro
// un Offstage — e un Offstage resta buildato e montato — quindi ogni
// _PluginPageBody.initState() creava un DiscoveryBloc per ogni catalogo del
// proprio plugin e dispatchava LoadCatalogEvent: N plugin × M cataloghi RPC
// GetCatalog prima del primo frame, tutte in gara con la sola riga che
// l'utente vede. Solo il plugin visibile deve caricare; gli altri al primo
// accesso.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogResponse,
        PluginInfo,
        SearchFilter,
        SearchFiltersResponse;
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/home_screen.dart';

/// 3 plugin × 3 cataloghi: la configurazione tipica di una TV Stick con
/// qualche plugin installato in più.
List<PluginInfo> _plugins() => [
      for (final id in const ['p0', 'p1', 'p2'])
        PluginInfo(
          pluginId: id,
          name: 'Plugin $id',
          catalogs: [
            for (var i = 0; i < 3; i++) CatalogDef(id: '${id}c$i'),
          ],
        ),
    ];

/// Scripted repository: records every catalog the UI asks for. The catalog
/// itself is empty on purpose — this probe is about *how many* catalogs get
/// requested at cold start, not about the cards.
class _FakeRepo implements MediaRepository {
  final List<String> requested = [];

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<PluginInfo>> listPlugins() async => _plugins();

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    requested.add('$pluginId/$catalogId');
    return (
      catalog: CatalogResponse(items: const [], hasMore: false),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      null;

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUp(() {
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  Future<void> mountHome(WidgetTester tester) async {
    // A TV frame, not the 800×600 test default: the side nav is sized as a
    // fraction of the width and overflows a phone-sized surface.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // PluginsLoaded → the plugin pages build → their LoadCatalogEvent hits
    // the fake repo. No pumpAndSettle: the home has looping shimmer/ticker
    // animations that never settle.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('a freddo carica solo i cataloghi del plugin visibile',
      (tester) async {
    final pluginBloc = getIt<PluginBloc>();
    addTearDown(pluginBloc.close);

    await mountHome(tester);

    // 3 plugin × 3 cataloghi montati in Offstage = 9 GetCatalog; il solo
    // plugin visibile (p0) deve arrivare a 3.
    expect(repo.requested.toSet(), {'p0/p0c0', 'p0/p0c1', 'p0/p0c2'});
  });
}
