// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_details_screen.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';

/// A plugin that does not tag its season's rows as episodes: the season
/// directory browse answers on `items`, `episodes` empty. The TV series page
/// (series_page_layout/page.dart's _loadSeason) and every other Browse
/// consumer (episodesOf, DiscoveryBloc) take that shape as playable; the
/// desktop/mobile seasons grid read `episodes` alone and showed an empty one.
class _ItemsOnlyRepo extends MediaRepository {
  _ItemsOnlyRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  final Map<String, int> browseCalls = {};

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      _seriesDetails;

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    browseCalls[parentId] = (browseCalls[parentId] ?? 0) + 1;
    return BrowseResponse(items: _items);
  }

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];
}

final _items = [
  CatalogItem(
      id: 'ep-1',
      title: 'Episodio 1',
      episodeNumber: 1,
      seasonNumber: 1,
      posterUrl: 'ep1-poster'),
  CatalogItem(
      id: 'ep-2', title: 'Episodio 2', episodeNumber: 2, seasonNumber: 1),
];

final _seriesDetails = DetailsResponse(
  item: CatalogItem(id: 'show', title: 'Serie', mediaType: 'series'),
  series: SeriesDetails(seasons: [
    SeasonInfo(
        number: 1, label: 'Stagione 1', directoryId: 's1', episodeCount: 2),
  ]),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'una stagione che risponde su `items` riempie la griglia episodi '
      'invece di mostrare «Nessun episodio.»', (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await getIt.reset();
    final repo = _ItemsOnlyRepo(await SharedPreferences.getInstance());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerSingleton(
        StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
    addTearDown(getIt.reset);

    await tester.pumpWidget(const MaterialApp(
      home: DesktopDetailsScreen(pluginId: 'p', mediaId: 'show'),
    ));
    // Details land, then the seasons grid's Browse for S1.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(repo.browseCalls['s1'], 1);
    // The card labels each row «<numero>. <titolo>».
    expect(find.text('1. Episodio 1'), findsOneWidget);
    expect(find.text('2. Episodio 2'), findsOneWidget);
    expect(find.text('Nessun episodio.'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
  });
}
