// Regression (Android TV, animazioni accese): un tocco breve su Giù poteva
// attraversare tutte le righe. Il cambio riga parcheggia il focus, il rilascio
// arrivava lì e nessuno fermava la ripetizione.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogItem,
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

List<PluginInfo> _plugins() => [
      PluginInfo(pluginId: 'p0', name: 'Plugin', catalogs: [
        for (var i = 0; i < 5; i++) CatalogDef(id: 'c$i', name: 'Riga $i'),
      ]),
    ];

class _FakeRepo implements MediaRepository {
  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<PluginInfo>> listPlugins() async => _plugins();

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    return (
      catalog: CatalogResponse(items: [
        for (var i = 0; i < 4; i++)
          CatalogItem(id: '$catalogId-$i', title: '$catalogId film $i'),
      ], hasMore: false),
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

  // The row the focus is in, by the card that has it.
  String row() {
    final c = FocusManager.instance.primaryFocus!.context!;
    String? id;
    void look(Element e) {
      final w = e.widget;
      if (w is Text && (w.data ?? '').contains(' film ')) {
        id ??= w.data!.split(' ').first;
      }
      e.visitChildren(look);
    }

    (c as Element).visitChildren(look);
    return id ?? 'fuori: ${FocusManager.instance.primaryFocus}';
  }

  // Row switches are paced by the real clock, the hold by the test's.
  Future<void> pass(WidgetTester tester, int ms) async {
    for (var t = 0; t < ms; t += 50) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('un tocco breve = una riga; tenuto premuto continua',
      (tester) async {
    final pluginBloc = getIt<PluginBloc>();
    addTearDown(pluginBloc.close);
    await mountHome(tester);
    await pass(tester, 600);
    expect(row(), 'c0');

    // As `input keyevent 20`: up before the next frame.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await pass(tester, 1800);
    expect(row(), 'c1');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await pass(tester, 850);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await pass(tester, 900);
    final at = int.parse(row().substring(1));
    expect(at, inInclusiveRange(3, 4));

    // And back up by one.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
    await pass(tester, 1500);
    expect(row(), 'c${at - 1}');
  });
}
