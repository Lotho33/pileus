// Regression (home mobile): il catalogo pseudo «Nuovi episodi» — che
// `withNewEpisodesRow` infila in posizione 1 di ogni plugin — era scelto
// come hero da `_heroCatalog`, che prende il primo catalogo non-live. Su un
// plugin IPTV con la live al primo posto (`[live, film]`) l'eroe diventa
// quella riga: vuota per la maggior parte dei profili, quindi in alto ci va
// il `ColoredBox` di riserva alto 420-560 px al posto del primo film del VOD.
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
import 'package:pileus/features/media/new_episodes.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';
import 'package:pileus/mobile/widgets/mobile_hero.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Plugin IPTV tipo: la live al primo posto, poi il VOD. `listPlugins` passa
/// dalla stessa `withNewEpisodesRow` della `MediaRepository` vera, così il
/// catalogo pseudo è in posizione 1, davanti al catalogo del plugin.
class _FakeRepo implements MediaRepository {
  _FakeRepo(this.newEpisodes);

  final List<CatalogItem> newEpisodes;

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    if (isNewEpisodesCatalog(catalogId)) {
      return (
        catalog: CatalogResponse(
            items: page <= 1 ? newEpisodes : const [], hasMore: false),
        fromCache: false,
        stale: false,
      );
    }
    return (
      catalog: CatalogResponse(
        items: catalogId == 'film'
            ? [CatalogItem(id: 'm1', title: 'Primo film', mediaType: 'movie')]
            : const [],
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
  Future<List<PluginInfo>> listPlugins() async => withNewEpisodesRow([
        PluginInfo(
          pluginId: 'iptv',
          name: 'IPTV',
          isReady: true,
          catalogs: [
            CatalogDef(id: 'live', name: 'Dirette', type: 'live'),
            CatalogDef(id: 'film', name: 'Film'),
          ],
        ),
      ]);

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

  Future<void> mountHome(
      WidgetTester tester, List<CatalogItem> newEpisodes) async {
    repo = _FakeRepo(newEpisodes);
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const MobileHomeScreen()),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // PluginsLoaded → la pagina plugin monta hero e righe. Niente
    // pumpAndSettle: la home ha animazioni che non si fermano mai.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  // Il poll di PluginBloc (30 s) resta pendito: chiuderlo dentro il corpo del
  // test, non in tearDown — l'invariante sui timer gira prima dei tearDown.
  void stopPoll() => getIt<PluginBloc>().close();

  testWidgets(
      'plugin con la live al primo posto: l\'eroe è il primo catalogo del '
      'plugin, non la riga «Nuovi episodi» vuota', (tester) async {
    await mountHome(tester, const []);

    // Prima della correzione l'eroe era il catalogo pseudo (vuoto): nessun
    // MobileHero, solo il ColoredBox di riserva da 420-560 px in alto.
    expect(find.byType(MobileHero), findsOneWidget,
        reason: 'l\'eroe del plugin era la riga «Nuovi episodi» vuota');
    final hero = tester.widget<MobileHero>(find.byType(MobileHero));
    expect(hero.item.id, 'm1');
    expect(hero.item.title, 'Primo film');
    stopPoll();
  });

  testWidgets(
      'con un episodio nuovo la riga resta una riga: tutti i suoi item '
      'restano visibili e l\'eroe è del catalogo del plugin', (tester) async {
    await mountHome(tester, [
      CatalogItem(
          id: 's1',
          title: 'Una serie TV',
          mediaType: 'series',
          badge: 'new_episode'),
    ]);

    final hero = tester.widget<MobileHero>(find.byType(MobileHero));
    expect(hero.item.id, 'm1',
        reason: 'l\'eroe era il catalogo pseudo, una serie non richiesta dal '
            'catalogo che il profilo sta guardando');
    expect(find.text('Una serie TV'), findsWidgets,
        reason: 'skipFirst si era mangiato il primo item della riga');
    stopPoll();
  });
}
