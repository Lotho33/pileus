// TV home, "Continua a guardare": until the details came, the card's small
// still was drawn across the whole screen, and again at every card.
import 'dart:async';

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
import 'package:pileus/features/media/presentation/widgets/home_hero_background.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';

List<ContinueWatchingItem> _cwItems() => [
      for (var i = 1; i <= 3; i++)
        ContinueWatchingItem(
            providerID: 'p1',
            playableID: 'ep_$i',
            parentID: 'series_$i',
            title: 'Episodio $i',
            showTitle: 'Show $i',
            poster: 'http://x/still_$i.jpg',
            progressTime: 100,
            totalTime: 200),
    ];

class _FakeRepo implements MediaRepository {
  final details = <String, Completer<DetailsResponse>>{};

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<PluginInfo>> listPlugins() async => [
        PluginInfo(
          pluginId: 'p1',
          name: 'Plugin 1',
          catalogs: [CatalogDef(id: 'p1c0')],
        ),
      ];

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    return (
      catalog: CatalogResponse(
        items: [CatalogItem(id: 'cat_1', title: 'Card', posterUrl: '')],
        hasMore: false,
      ),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      _cwItems();

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => null;

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) =>
      (details[mediaId] = Completer()).future;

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
    RowHoldPacer.reset();
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
    getIt.registerSingleton(
        StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  });

  tearDown(() async => getIt.reset());

  testWidgets('no small still across the screen while the details come',
      (tester) async {
    addTearDown(getIt<PluginBloc>().close);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp.router(
        routerConfig: GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
    ])));
    Future<void> wait() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        tester.takeException();
      }
    }

    // What the hero would put on the whole screen: see its _urlFor.
    List<String> picture() {
      final it = tester
          .widget<HomeHeroBackground>(find.byType(HomeHeroBackground).first)
          .item!;
      return [it.title, it.extra['fanart_url'] ?? '', it.posterUrl];
    }

    await wait();
    expect(picture(), ['Show 1', '', '']);
    // On to the second before the first has answered: its answer is kept.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await wait();
    expect(picture(), ['Show 2', '', '']);
    repo.details['series_1']!.complete(DetailsResponse(
        series: SeriesDetails(
            fanartUrl: 'http://x/fanart.jpg', posterUrl: 'http://x/p.jpg')));
    await wait();
    expect(picture(), ['Show 2', '', '']);
    // Nothing better will come: the still it is.
    repo.details['series_2']!.completeError(const GrpcError.notFound());
    await wait();
    expect(picture().sublist(0, 2), ['Show 2', 'http://x/still_2.jpg']);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await wait();
    expect(picture().sublist(0, 2), ['Show 1', 'http://x/fanart.jpg']);
    await tester.pumpWidget(const SizedBox());
  });
}
