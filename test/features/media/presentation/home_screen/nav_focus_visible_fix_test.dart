// The TV side menu: the veil over the page was drawn over the menu too, and
// the page being shown had a border stronger than the focused entry's, focused
// or not (Android TV emulator, 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/home_screen.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRepo implements MediaRepository {
  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<PluginInfo>> listPlugins() async => [
        for (var i = 1; i <= 12; i++)
          PluginInfo(
              pluginId: 'p$i',
              name: 'Plugin $i',
              catalogs: [CatalogDef(id: 'c', name: 'Film')]),
      ];

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
          String pluginId, String catalogId,
          {int page = 1,
          int ttlSeconds = 0,
          bool forceRefresh = false}) async =>
      (
        catalog: CatalogResponse(
            items: [CatalogItem(id: 'cat_1', title: 'Card')], hasMore: false),
        fromCache: false,
        stale: false,
      );

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [
        ContinueWatchingItem(
            providerID: 'p1',
            playableID: 'm1',
            parentID: '',
            title: 'Film visto',
            poster: '',
            progressTime: 100,
            totalTime: 200)
      ];

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => null;

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(item: CatalogItem(id: mediaId, title: 'Film visto'));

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
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    RowHoldPacer.reset();
    final repo = _FakeRepo();
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
    getIt.registerSingleton(
        StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  });
  tearDown(getIt.reset);

  Future<void> open(WidgetTester tester) async {
    addTearDown(getIt<PluginBloc>().close);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp.router(
        routerConfig: GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
    ])));
  }

  Color border(WidgetTester tester, String label) {
    final c = tester.widget<AnimatedContainer>(find
        .ancestor(
            of: find.text(label), matching: find.byType(AnimatedContainer))
        .first);
    return ((c.decoration! as BoxDecoration).border! as Border).top.color;
  }

  testWidgets('menu: in front of the veil, one border only', (tester) async {
    await open(tester);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Impostazioni').hitTestable(), findsOneWidget);
    expect(border(tester, 'Plugin 1').a, 1);
    expect(border(tester, 'Plugin 2').a, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    expect(border(tester, 'Plugin 1').a, 0);
    expect(border(tester, 'Plugin 2').a, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('menu: it scrolls only for an entry out of view', (tester) async {
    await open(tester);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    Future<void> press(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    double y(int n) => tester.getTopLeft(find.text('Plugin $n')).dy;
    await press(LogicalKeyboardKey.arrowLeft);
    final top = y(1), row = y(2) - top;
    await press(LogicalKeyboardKey.arrowDown);
    expect(y(1), top);
    for (var i = 0; i < 10; i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(find.text('Plugin 12').hitTestable(), findsOneWidget);
    expect(border(tester, 'Plugin 12').a, 1);
    // Back up: still until the first one in view, then by one row.
    final last = y(12);
    await press(LogicalKeyboardKey.arrowUp);
    expect(y(12), last);
    for (var i = 0; i < 10; i++) {
      await press(LogicalKeyboardKey.arrowUp);
    }
    expect(y(1), moreOrLessEquals(top, epsilon: row / 2));
    expect(find.text('Plugin 1').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
