// Regression (home mobile): `withNewEpisodesRow` escludeva i plugin audio
// solo dai `type` dei loro cataloghi, mai dalla capability dichiarata. Un
// plugin musicale con `capabilities: ['music']` e cataloghi non etichettati
// (il caso che `plugin_kinds.dart` documenta: il server omette quelli tornati
// vuoti) riceveva la riga pseudo «Nuovi episodi delle tue serie», mentre
// `PluginKinds.of` lo manda alla home audio: lì la riga esce con il titolo e
// il vuoto sotto, perché `tracksOf` tiene solo item audio e le card sono
// `mediaType: 'series'` → `rows = 0` → `SizedBox(height: 0)`.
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
import 'package:pileus/core/utils/media_type.dart';
import 'package:pileus/features/audio/presentation/audio_home.dart';
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/new_episodes.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Plugin musicale: capability dichiarata, cataloghi senza `type`.
PluginInfo musicPlugin() => PluginInfo(
      pluginId: 'yt',
      name: 'Musica',
      isReady: true,
      capabilities: ['music'],
      catalogs: [
        CatalogDef(id: 'albums', name: 'Album'),
        CatalogDef(id: 'artists', name: 'Artisti'),
      ],
    );

class _FakeRepo implements MediaRepository {
  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    if (isNewEpisodesCatalog(catalogId)) {
      return (
        catalog: CatalogResponse(
            items: page <= 1
                ? [
                    CatalogItem(
                        id: 's1',
                        title: 'Una serie TV',
                        mediaType: 'series',
                        badge: 'new_episode'),
                  ]
                : const [],
            hasMore: false),
        fromCache: false,
        stale: false,
      );
    }
    return (
      catalog: CatalogResponse(items: const [], hasMore: false),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse();

  @override
  Future<List<PluginInfo>> listPlugins() async =>
      withNewEpisodesRow([musicPlugin()]);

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

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    getIt.registerLazySingleton<ActivePluginController>(
        ActivePluginController.new);
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(getIt()));
    PluginKinds.resetForTest();
  });

  tearDown(() async => getIt.reset());

  test('la capability music tiene fuori la riga, anche coi cataloghi nudi', () {
    final p = musicPlugin();
    expect(PluginKinds.of(p), MediaKind.music,
        reason: 'la home di questo plugin è AudioHome');
    expect(withNewEpisodesRow([p]).single.catalogs.map((c) => c.id),
        ['albums', 'artists'],
        reason: 'la riga «Nuovi episodi» non appartiene a un plugin musicale');
    // E due volte non la aggiunge.
    expect(withNewEpisodesRow(withNewEpisodesRow([p])).single.catalogs,
        hasLength(2));
  });

  testWidgets('la home audio del plugin musicale non mostra la riga vuota',
      (tester) async {
    getIt.registerSingleton<MediaRepository>(_FakeRepo());
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(getIt()));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(getIt()));
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          // La home non possiede un Scaffold: è la shell a darlo, e le
          // sezioni audio hanno InkWell che pretendono un Material.
          builder: (_, __) => const Scaffold(body: MobileHomeScreen())),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byType(AudioHome), findsOneWidget,
        reason: 'il plugin è musicale: la home è AudioHome');
    expect(find.text('Nuovi episodi delle tue serie'), findsNothing,
        reason: 'la riga usciva col titolo e il vuoto sotto');
    // Il poll di PluginBloc (30 s) resta pendito: chiuderlo qui, i tearDown
    // girano dopo l'invariante sui timer.
    getIt<PluginBloc>().close();
  });
}
