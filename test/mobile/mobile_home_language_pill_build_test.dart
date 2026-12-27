// Regression (mobile home, PWA web su iPad): ogni card del manifesto costruiva
// il pill della lingua anche quando l'elemento non porta alcuna info su
// lingua o sottotitoli. `LanguageBadgePill` si riduceva a `SizedBox.shrink()`,
// ma il `Positioned` che lo contiene, il pill stesso e un passaggio completo
// su `languageBadges` — che a sua volta compilava un `RegExp` a ogni chiamata
// — erano già stati costruiti. Sono widget per card, e le righe della home si
// ricostruiscono man mano che si scorre (cacheExtent + load-more), quindi il
// lavoro si ripete a ogni build della riga su una home con tutte le card
// montate.
//
// Il test conta i widget costruiti: con elementi senza lingua il pill non deve
// essere costruito nemmeno una volta; con elementi che la portano, il pill e
// la sua etichetta restano esattamente uno per card (aspect invariato).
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
        CatalogItem,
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
import 'package:pileus/mobile/widgets/mobile_poster_card.dart';
import 'package:pileus/shared/widgets/language_badge.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Un catalogo con [count] elementi, tutti senza poster (la card monta il
/// _Fallback: nessuna immagine di rete in un widget test) e senza pagine
/// successive (nessuna richiesta di load-more: il conteggio resta quello del
/// primo build).
class _FakeRepo implements MediaRepository {
  List<CatalogItem> items = const [];

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
          String pluginId, String catalogId,
          {int page = 1,
          int ttlSeconds = 0,
          bool forceRefresh = false}) async =>
      (
        catalog: CatalogResponse(items: items, hasMore: false),
        fromCache: false,
        stale: false,
      );

  @override
  Future<List<PluginInfo>> listPlugins() async => [
        PluginInfo(
          pluginId: 'p0',
          name: 'Plugin 0',
          isReady: true,
          catalogs: [
            // disableHeroBackground: nessun hero, quindi l'unica cosa montata
            // sono le card della riga (l'hero emette una getDetails in più).
            CatalogDef(
                id: 'c0', name: 'Catalogo 0', disableHeroBackground: true),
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

CatalogItem _item(String id, {String? lang}) => CatalogItem(
      id: id,
      title: 'Titolo $id',
      extra: lang == null ? const [] : [MapEntry('lang', lang)],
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

  /// iPad Safari: `pointer: coarse` → `webResponsive` sceglie il flavor mobile
  /// (lib/web/web_responsive.dart), quindi la home è `MobileHomeScreen`.
  /// Viewport logico 1024×1366, come un iPad in portrait.
  Future<void> mountHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(2048, 2732);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const MobileHomeScreen()),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // Niente pumpAndSettle: la home ha animazioni che non si fermano mai.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // Il poll di PluginBloc (30 s) resta pendito: chiuderlo qui, non in
    // tearDown — l'invariante sui timer gira prima dei tearDown.
    addTearDown(() => getIt<PluginBloc>().close());
  }

  testWidgets('una card senza lingua non costruisce il pill', (tester) async {
    repo.items = [for (var i = 0; i < 12; i++) _item('n$i')];
    await mountHome(tester);

    final cards = find.byType(MobilePosterCard).evaluate().length;
    expect(cards, greaterThan(0),
        reason: 'la riga non ha montato nessuna card');
    expect(find.byType(LanguageBadgePill).evaluate().length, 0,
        reason: 'ogni card senza lingua costruiva un Positioned + un '
            'LanguageBadgePill che si riducevano a SizedBox.shrink()');
    expect(find.text('ITA'), findsNothing);
  });

  testWidgets('una card con lingua mostra il pill (aspect invariato)',
      (tester) async {
    repo.items = [
      for (var i = 0; i < 12; i++) _item('n$i', lang: 'ita'),
    ];
    await mountHome(tester);

    final cards = find.byType(MobilePosterCard).evaluate().length;
    expect(cards, greaterThan(0));
    expect(find.byType(LanguageBadgePill).evaluate().length, cards,
        reason: 'il pill delle card con lingua non deve sparire');
    expect(find.text('ITA').evaluate().length, cards);
  });
}
