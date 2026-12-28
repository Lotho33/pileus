// With the server off the phone home kept a big empty box (over half the
// screen) where the featured title goes: the hero drew its loading box for
// anything but a loaded, non-empty catalog, an error included.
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
        CatalogResponse,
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
        // Il primo catalogo fa da contenuto in evidenza.
        CatalogDef(id: 'rotto', name: 'Catalogo rotto'),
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

  double top(WidgetTester tester) =>
      tester.getTopLeft(find.text('Catalogo rotto')).dy;

  testWidgets('server off: no empty box, the row says what is wrong',
      (tester) async {
    await mountHome(tester);
    expect(find.text('Riprova'), findsOneWidget);
    expect(top(tester), lessThan(300),
        reason: 'the row sat under an empty box over half a screen tall');
    stopPoll();
  });

  testWidgets('an empty catalog leaves no box either', (tester) async {
    repo.brokenAnswer = (
      catalog: CatalogResponse(items: const [], hasMore: false),
      fromCache: false,
      stale: false,
    );
    await mountHome(tester);
    expect(
        tester
            .widgetList<SizedBox>(find.byType(SizedBox))
            .where((b) => (b.height ?? 0) >= 420 && b.width == null),
        isEmpty);
    stopPoll();
  });
}
