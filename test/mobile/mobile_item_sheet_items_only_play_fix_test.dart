// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/mobile/mobile_item_sheet.dart';

/// A plugin that does not tag its season's rows as episodes: the season
/// directory browse answers on `items`, `episodes` empty. Every other browse
/// consumer in the app (episodesOf, loadSeasonEpisodes, discovery_bloc) takes
/// that shape as playable, and mobile_details_screen.dart's "Riproduci 1ª
/// puntata" was fixed for exactly this — the long-press sheet's «Riproduci»
/// was not.
class _ItemsOnlyRepo extends MediaRepository {
  _ItemsOnlyRepo(SharedPreferences prefs, {this.seasonIsEmpty = false})
      : super(prefs, AuthInterceptor());

  /// The browse answers on neither channel — nothing playable at all.
  final bool seasonIsEmpty;

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      _seriesDetails;

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      seasonIsEmpty ? BrowseResponse() : BrowseResponse(items: _items);

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      // A series directory holds no streams of its own: only its episodes do.
      StreamsResponse(
          sources: mediaId.startsWith('ep-')
              ? [StreamSource(id: 'st-$mediaId')]
              : const []);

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

final _seriesItem =
    CatalogItem(id: 'show', title: 'Serie', mediaType: 'series');

final _seriesDetails = DetailsResponse(
  item: _seriesItem,
  series: SeriesDetails(seasons: [
    SeasonInfo(
        number: 1, label: 'Stagione 1', directoryId: 's1', episodeCount: 2),
  ]),
);

/// The page the sheet sits on: one button that opens the long-press sheet,
/// the way a home card does. The Scaffold is what mobile_shell.dart provides
/// around every mobile page — a SnackBar has nowhere to go without one.
class _SheetHost extends StatelessWidget {
  const _SheetHost();

  @override
  Widget build(BuildContext context) => Scaffold(
        body: ElevatedButton(
          onPressed: () => showItemSheet(context, 'p', _seriesItem),
          child: const Text('apri'),
        ),
      );
}

/// Opens the sheet, taps «Riproduci», and returns the routes taken: the
/// `/player` pushes and the `/details` pushes, in order.
Future<
    ({
      List<String> routes,
      List<({String mediaId, Map<String, dynamic> extra})> pushes
    })> _tapPlayInSheet(WidgetTester tester, _ItemsOnlyRepo repo) async {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await getIt.reset();
  getIt.registerSingleton<MediaRepository>(repo);
  addTearDown(getIt.reset);

  final routes = <String>[];
  final pushes = <({String mediaId, Map<String, dynamic> extra})>[];
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, __) => const _SheetHost()),
    GoRoute(
        path: '/details/:pluginId/:mediaId',
        builder: (_, state) {
          routes.add('details:${state.pathParameters['mediaId']}');
          return const SizedBox.shrink();
        }),
    GoRoute(
        path: '/player/:pluginId/:mediaId',
        builder: (_, state) {
          pushes.add((
            mediaId: state.pathParameters['mediaId'] ?? '',
            extra: (state.extra as Map<String, dynamic>?) ?? const {},
          ));
          return const SizedBox.shrink();
        }),
  ]);

  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pump();

  // Long press on the series card → the sheet.
  tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed!.call();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));

  // showItemSheet takes the one app-wide TapGuard slot (350 ms, real clock —
  // flutter_test's fake async does not move it) and resolveAndPlay asks for
  // the same slot, so wait the window out for real or the tap is swallowed.
  await tester
      .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));

  final play = find.widgetWithText(FilledButton, 'Riproduci');
  expect(play, findsOneWidget);
  tester.widget<FilledButton>(play).onPressed!.call();
  // CW lookup → GetDetails → season browse → GetStreams → the push.
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  return (routes: routes, pushes: pushes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'a season that answers on `items` plays its first episode from the '
      'sheet instead of opening the Info page', (tester) async {
    final repo = _ItemsOnlyRepo(await SharedPreferences.getInstance());

    final taken = await _tapPlayInSheet(tester, repo);

    // Without the episodesOf fallback the sheet read `b.episodes` (empty),
    // fell through and pushed /details/show: «Riproduci» opened the Info page.
    expect(taken.routes, isEmpty);
    expect(taken.pushes, hasLength(1));
    expect(taken.pushes.first.mediaId, 'ep-1');
    expect(taken.pushes.first.extra['title'], 'Episodio 1');
    expect(taken.pushes.first.extra['parentId'], 'show');
    expect(taken.pushes.first.extra['episodeList'], ['ep-1', 'ep-2']);
    expect(taken.pushes.first.extra['episodeTitles'],
        ['Episodio 1', 'Episodio 2']);
    expect(taken.pushes.first.extra['episodeThumbs'], ['ep1-poster', '']);
    expect(taken.pushes.first.extra['episodeNumbers'], [1, 2]);
    expect(taken.pushes.first.extra['episodeIndex'], 0);
    expect(taken.pushes.first.extra['allSeasonIds'], ['s1']);
    expect(taken.pushes.first.extra['streamId'], 'st-ep-1');

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'a season with nothing playable says so from the sheet instead of '
      'navigating anywhere', (tester) async {
    final repo = _ItemsOnlyRepo(await SharedPreferences.getInstance(),
        seasonIsEmpty: true);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)));

    final taken = await _tapPlayInSheet(tester, repo);

    expect(taken.routes, isEmpty);
    expect(taken.pushes, isEmpty);
    expect(find.textContaining('Impossibile caricare gli episodi'),
        findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
  });
}
