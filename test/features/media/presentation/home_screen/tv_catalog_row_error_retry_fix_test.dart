// Regression (TV home): la riga catalogo in errore mostrava il messaggio
// friendly ma nessun «Riprova» — l'utente vedeva il motivo del fallimento e
// non poteva fare nulla se non aspettare il retry silenzioso di DiscoveryBloc
// (10 s) o il poll di PluginBloc (30 s). Desktop
// (desktop_home_screen.dart) e mobile (_RowErrorBody) abbinavano già
// messaggio e pulsante: la TV ora fa lo stesso.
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

/// «rotto» fallisce a ogni chiamata, «ok» risponde vuoto (nessuna card
/// montata: nessuna immagine di rete in un widget test).
class _FakeRepo implements MediaRepository {
  final List<String> requested = [];
  GrpcError error = const GrpcError.unavailable();

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    requested.add('$pluginId/$catalogId');
    if (catalogId == 'rotto') throw error;
    return (
      catalog: CatalogResponse(items: const [], hasMore: false),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<List<PluginInfo>> listPlugins() async => [
        PluginInfo(
          pluginId: 'p0',
          name: 'Plugin 0',
          isReady: true,
          catalogs: [
            // disableHeroBackground: nessun hero, nessun RPC extra.
            CatalogDef(
                id: 'rotto',
                name: 'Catalogo rotto',
                disableHeroBackground: true),
            CatalogDef(
                id: 'ok', name: 'Catalogo ok', disableHeroBackground: true),
          ],
        ),
      ];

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
    final pluginBloc = getIt<PluginBloc>();
    // Il poll di PluginBloc (30 s) e il retry della riga (10 s) restano
    // penditi: chiuderli dentro il corpo del test, non in tearDown.
    addTearDown(pluginBloc.close);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // PluginsLoaded → la pagina plugin si builda → i LoadCatalogEvent
    // arrivano al fake repo. Niente pumpAndSettle: animazioni che non
    // si fermano mai.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('la riga catalogo in errore mostra il messaggio', (tester) async {
    await mountHome(tester);

    expect(repo.requested, contains('p0/rotto'),
        reason: 'la riga non ha mai chiesto il catalogo');
    expect(find.text('Operazione non riuscita: server non raggiungibile.'),
        findsOneWidget,
        reason: 'il messaggio friendly non era visibile');
  });

  testWidgets('un errore interno: il messaggio del server, non quello di gRPC',
      (tester) async {
    repo.error = const GrpcError.internal('il plugin non ha risposto');
    await mountHome(tester);
    expect(find.text('il plugin non ha risposto'), findsOneWidget);
    expect(find.textContaining('gRPC'), findsNothing);
    expect(find.textContaining('INTERNAL'), findsNothing);
  });

  testWidgets('la riga catalogo in errore ha «Riprova» e lo premuto riscarica',
      (tester) async {
    await mountHome(tester);

    expect(find.text('Riprova'), findsOneWidget,
        reason: 'la riga in errore non offriva alcun riprova');
    final before = repo.requested.where((r) => r == 'p0/rotto').length;
    await tester.tap(find.text('Riprova'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(repo.requested.where((r) => r == 'p0/rotto').length,
        greaterThan(before),
        reason: '«Riprova» non riscaricava la riga');
  });
}
