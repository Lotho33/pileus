// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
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
/// directory browse answers on `items`, `episodes` empty. Every other browse
/// consumer in the app (episodesOf, loadSeasonEpisodes, the desktop season
/// grid, mobile's _play) takes that shape as playable; the desktop
/// "Riproduci 1ª puntata" did not.
class _ItemsOnlyRepo extends MediaRepository {
  _ItemsOnlyRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  /// Every id GetStreams was asked about, in order.
  final List<String> streamCalls = [];

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      _seriesDetails;

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse(items: _items);

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async {
    streamCalls.add(mediaId);
    // A series directory holds no streams of its own: only its episodes do.
    // This is what turns the series id into «Nessuna sorgente disponibile».
    return StreamsResponse(
        sources: mediaId.startsWith('ep-')
            ? [StreamSource(id: 'st-$mediaId')]
            : const []);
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

/// Taps "Riproduci 1ª puntata" and returns the player route it pushed
/// (null: nothing was pushed).
Future<({String mediaId, Map<String, dynamic> extra})?> _tapPlayFirstEpisode(
    WidgetTester tester, _ItemsOnlyRepo repo) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await getIt.reset();
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  final launches = <({String mediaId, Map<String, dynamic> extra})>[];
  final router = GoRouter(routes: [
    GoRoute(
      path: '/',
      builder: (_, __) =>
          const DesktopDetailsScreen(pluginId: 'p', mediaId: 'show'),
    ),
    GoRoute(
      path: '/player/:pluginId/:mediaId',
      builder: (_, state) {
        launches.add((
          mediaId: state.pathParameters['mediaId'] ?? '',
          extra: (state.extra as Map<String, dynamic>?) ?? const {},
        ));
        return const SizedBox.shrink();
      },
    ),
  ]);
  addTearDown(router.dispose);

  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  // Details land (the button is disabled until then), the CW lookup resolves.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }

  final button = find.widgetWithText(FilledButton, 'Riproduci 1ª puntata');
  expect(button, findsOneWidget);
  tester.widget<FilledButton>(button).onPressed!.call();
  // Season browse → GetStreams → the push.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  return launches.isEmpty ? null : launches.first;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'a season that answers on `items` still plays its first episode '
      'instead of sending the series id to the player', (tester) async {
    final repo = _ItemsOnlyRepo(await SharedPreferences.getInstance());

    final launch = await _tapPlayFirstEpisode(tester, repo);

    // Without the items fallback the tap fell through to the movie branch and
    // asked for sources on the series' own id ('show'), a folder that has
    // none — «Nessuna sorgente disponibile», and no push at all.
    expect(launch, isNotNull);
    expect(repo.streamCalls, isNot(contains('show')));
    expect(launch!.mediaId, 'ep-1');
    expect(launch.extra['title'], 'Episodio 1');
    expect(launch.extra['parentId'], 'show');
    expect(launch.extra['episodeList'], ['ep-1', 'ep-2']);
    expect(launch.extra['episodeTitles'], ['Episodio 1', 'Episodio 2']);
    expect(launch.extra['episodeThumbs'], ['ep1-poster', '']);
    expect(launch.extra['episodeNumbers'], [1, 2]);
    expect(launch.extra['episodeIndex'], 0);
    expect(find.textContaining('Nessuna sorgente disponibile'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
  });

  // A second push-asserting shape cannot live here: PlayerLaunchGuard /
  // TapGuard hold one process-wide timestamp on the real clock (1200 ms /
  // 350 ms), so a later push in the same file is swallowed. The episode-tagged
  // shape stays covered by episodesOf's own unit test.
}