// Regression (mobile home): una riga catalogo la cui richiesta fallisce
// spariva del tutto — `_CatalogRow` renderizzava `SizedBox.shrink()` su
// `DiscoveryError`, senza messaggio e senza "Riprova" — e nulla la riportava:
// il poll di PluginBloc e LiveRowsRefresher mandano solo RefreshCatalogEvent,
// che `_onRefreshCatalog` scarta quando lo stato non è DiscoveryLoaded.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogItem,
        CatalogResponse,
        PluginInfo,
        SearchFilter,
        SearchFiltersResponse;
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_event.dart';
import 'package:pileus/features/media/bloc/discovery_state.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// «rotto» fallisce a ogni chiamata, «ok» risponde (vuoto: la riga si
/// restringe da sola e non monta nessuna card, quindi nessuna immagine di
/// rete in un widget test).
class _FakeRepo implements MediaRepository {
  final List<String> requested = [];
  ({CatalogResponse catalog, bool fromCache, bool stale})? brokenAnswer;
  Object brokenError = const GrpcError.unavailable();

  int callsFor(String catalogId) =>
      requested.where((r) => r == catalogId).length;

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    requested.add(catalogId);
    if (catalogId == 'rotto') {
      final a = brokenAnswer;
      if (a != null) return a;
      throw brokenError;
    }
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
        // disableHeroBackground: nessun hero, così l'unica riga visibile è
        // quella in errore (l'hero in errore mostra solo il box grigio).
        CatalogDef(
            id: 'rotto', name: 'Catalogo rotto', disableHeroBackground: true),
        CatalogDef(id: 'ok', name: 'Catalogo ok', disableHeroBackground: true),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUp(() async {
    repo = _FakeRepo();
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerLazySingleton<ActivePluginController>(
        ActivePluginController.new);
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  Future<void> mountHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(414, 894);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const MobileHomeScreen()),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // PluginsLoaded → la pagina plugin monta le sue righe → il LoadCatalogEvent
    // di «rotto» fallisce. Niente pumpAndSettle: la home ha animazioni che non
    // si fermano mai.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  // Il poll di PluginBloc (30 s) resta pendito: chiuderlo dentro il corpo del
  // test, non in tearDown — l'invariante sui timer gira prima dei tearDown.
  void stopPoll() => getIt<PluginBloc>().close();

  testWidgets(
      'la riga in errore mostra il messaggio e "Riprova" invece di '
      'sparire', (tester) async {
    await mountHome(tester);

    expect(find.text('Catalogo rotto'), findsOneWidget,
        reason: 'la riga era sparita dalla home senza avviso');
    expect(find.text('Riprova'), findsOneWidget,
        reason: 'nessuna azione riportava la riga: solo il pull-to-refresh');
    stopPoll();
  });

  testWidgets('"Riprova" sulla riga in errore riscarica il catalogo',
      (tester) async {
    await mountHome(tester);

    final before = repo.callsFor('rotto');
    await tester.tap(find.text('Riprova'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(repo.callsFor('rotto'), greaterThan(before),
        reason: 'il pulsante non riscaricava la riga');

    // Server back: la stessa riga torna a populate.
    repo.brokenAnswer = (
      catalog: CatalogResponse(items: [
        CatalogItem(id: 'm1', title: 'Uno'),
      ], hasMore: false),
      fromCache: false,
      stale: false,
    );
    await tester.tap(find.text('Riprova'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Riprova'), findsNothing);
    expect(find.text('Uno'), findsOneWidget);
    stopPoll();
  });

  test('RefreshCatalogEvent non recupera un catalogo già in errore', () async {
    final bloc = DiscoveryBloc(repo);
    addTearDown(bloc.close);
    bloc.add(const LoadCatalogEvent(
        pluginId: 'p0', catalogId: 'rotto', cacheTtlSeconds: 0));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(bloc.state, isA<DiscoveryError>());

    // È l'evento che mandano il refresher live e il retry dei loghi: non
    // basta un errore per ripartire, serve un LoadCatalogEvent.
    bloc.add(const RefreshCatalogEvent(
        pluginId: 'p0', catalogId: 'rotto', cacheTtlSeconds: 0));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(bloc.state, isA<DiscoveryError>());
    expect(repo.callsFor('rotto'), 1);

    repo.brokenAnswer = (
      catalog: CatalogResponse(items: const [], hasMore: false),
      fromCache: false,
      stale: false,
    );
    bloc.add(const LoadCatalogEvent(
        pluginId: 'p0', catalogId: 'rotto', cacheTtlSeconds: 0));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(bloc.state, isA<DiscoveryLoaded>());
  });
}
