// Regression (desktop home): con il server irraggiungibile la riga catalogo
// spariva senza lasciare traccia — `_CatalogRowView` renderizzava
// `SizedBox.shrink()` su DiscoveryError, quindi l'utente vedeva la home con
// una riga in meno e nessuna spiegazione, e nulla la riportava se non un
// pull-to-refresh non discoverable. Il mobile (mobile_home_screen.dart) e la
// TV (sections.dart) mostrano invece un messaggio.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogResponse,
        PluginInfo,
        SearchFilter,
        SearchFiltersResponse;
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/continue_watching_event.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/desktop/desktop_home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// «rotto» fallisce a ogni chiamata, «ok» risponde vuoto (nessuna card
/// montata: nessuna immagine di rete in un widget test).
class _FakeRepo implements MediaRepository {
  final List<String> requested = [];
  Object brokenError = const GrpcError.unavailable();

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    requested.add(catalogId);
    if (catalogId == 'rotto') throw brokenError;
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
        // disableHeroBackground: nessun hero, nessun RPC extra.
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

  // Il poll di PluginBloc (30 s) e il retry della riga (10 s) restano penditi:
  // chiuderli dentro il corpo del test, non in tearDown.
  void stopPoll() => getIt<PluginBloc>().close();

  Future<void> mountHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    getIt<ContinueWatchingBloc>().add(const LoadContinueWatchingEvent());
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (_, __) => Scaffold(
          body: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: getIt<PluginBloc>()),
              BlocProvider.value(value: getIt<ContinueWatchingBloc>()),
            ],
            child: DesktopHomeScreen(plugin: _plugin()),
          ),
        ),
      ),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // Niente pumpAndSettle: la home ha animazioni che non si fermano mai.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('la riga in errore mostra il messaggio invece di sparire',
      (tester) async {
    await mountHome(tester);

    expect(repo.requested, contains('rotto'),
        reason: 'la riga non ha mai chiesto il catalogo');
    expect(find.text('Operazione non riuscita: server non raggiungibile.'),
        findsOneWidget,
        reason: 'la riga era sparita dalla home senza avviso');
    stopPoll();
  });

  testWidgets('"Riprova" sulla riga in errore riscarica il catalogo',
      (tester) async {
    await mountHome(tester);

    final before = repo.requested.where((r) => r == 'rotto').length;
    await tester.tap(find.text('Riprova'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
        repo.requested.where((r) => r == 'rotto').length, greaterThan(before),
        reason: 'il pulsante non riscaricava la riga');
    stopPoll();
  });
}
