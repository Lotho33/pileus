// Entering a profile, the TV home drew the first row (its title, its grey
// tiles) and then faded it into «Continua a guardare»: the two titles stood
// one over the other for a moment (Android TV emulator, 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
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
        for (var i = 1; i <= 2; i++)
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

  testWidgets('no crossfade from the first row at the start', (tester) async {
    await open(tester);
    final cw = find.text('Continua a guardare'), film = find.text('Film');
    var shown = 0;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      if (cw.evaluate().isEmpty) continue;
      shown++;
      expect(film, findsNothing, reason: 'frame $i');
    }
    expect(shown, greaterThan(20));
    // The focus is on its card.
    expect(FocusManager.instance.primaryFocus!.debugLabel,
        isNot('row-switch-park'));
    await tester.pumpWidget(const SizedBox());
  });
}
