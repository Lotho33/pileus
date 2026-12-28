// Home del telefono/iPad, scorrimento verticale: ogni riga che entrava nella
// pagina montava tutte le sue card in un solo fotogramma (30-50 ms su un
// dispositivo lento) e le righe appena uscite venivano distrutte, quindi
// tornando indietro si ripeteva tutto. Ora le card di una riga nuova si
// montano poche per fotogramma, e le righe vicine restano montate.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogDef, CatalogItem, CatalogResponse, PluginInfo;
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';
import 'package:pileus/mobile/widgets/mobile_poster_card.dart';
import 'package:pileus/mobile/widgets/staggered_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _rows = 14;

class _FakeRepo implements MediaRepository {
  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
          String pluginId, String catalogId,
          {int page = 1,
          int ttlSeconds = 0,
          bool forceRefresh = false}) async =>
      (
        catalog: CatalogResponse(items: [
          for (var i = 0; i < 20; i++)
            CatalogItem(id: '$catalogId-$i', title: 'Film $i'),
        ], hasMore: false),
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
            for (var i = 0; i < _rows; i++)
              CatalogDef(
                  id: 'c$i', name: 'Riga $i', disableHeroBackground: true),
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
  Future<Never> getMyList() => throw StateError('no my list');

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
    getIt.registerSingleton<MediaRepository>(_FakeRepo());
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(getIt()));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(getIt()));
    getIt.registerLazySingleton<ActivePluginController>(
        ActivePluginController.new);
  });

  tearDown(() async => getIt.reset());

  // Il poll di PluginBloc (30 s) va chiuso dentro il corpo del test.
  void stopPoll() => getIt<PluginBloc>().close();

  Future<ScrollPosition> mountHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp.router(
      routerConfig: GoRouter(routes: [
        GoRoute(
            path: '/',
            builder: (_, __) => const Scaffold(body: MobileHomeScreen())),
      ]),
    ));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    return tester
        .stateList<ScrollableState>(
            find.byType(Scrollable, skipOffstage: false))
        .firstWhere((s) => s.position.axis == Axis.vertical)
        .position;
  }

  Set<Element> cards(WidgetTester tester) => tester
      .elementList(find.byType(MobilePosterCard, skipOffstage: false))
      .toSet();

  testWidgets('scorrendo, una riga nuova monta poche card per fotogramma',
      (tester) async {
    final page = await mountHome(tester);
    // A pagina ferma in cima le card visibili ci sono tutte.
    expect(cards(tester), isNotEmpty);

    var before = cards(tester);
    var mounted = 0;
    for (var i = 0; i < 60; i++) {
      page.jumpTo(page.pixels + 20);
      await tester.pump(const Duration(milliseconds: 16));
      final now = cards(tester);
      final added = now.difference(before).length;
      expect(added, lessThanOrEqualTo(StaggeredCard.perFrame),
          reason: 'fotogramma $i: $added card montate insieme');
      mounted += added;
      before = now;
    }
    expect(mounted, greaterThan(20),
        reason: 'nessuna riga nuova: il test non prova nulla');

    // Fermi un momento: nessuna card resta segnaposto.
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(cards(tester).length,
        find.byType(StaggeredCard, skipOffstage: false).evaluate().length);
    stopPoll();
  });

  testWidgets('tornando indietro la riga appena vista non è rimontata',
      (tester) async {
    final page = await mountHome(tester);
    Element first() => tester.element(find.byWidgetPredicate(
        (w) => w is MobilePosterCard && w.item.id == 'c0-0',
        skipOffstage: false));
    final seen = first();

    page.jumpTo(900);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    page.jumpTo(0);
    await tester.pump(const Duration(milliseconds: 16));

    expect(first(), same(seen));
    stopPoll();
  });
}
