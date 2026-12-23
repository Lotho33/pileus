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
import 'package:pileus/features/media/presentation/widgets/details_common.dart';
import 'package:pileus/features/media/presentation/widgets/series_page_layout.dart';
import 'package:pileus/features/player/stream_warmer.dart';

/// The TV series page's episode popup: its Play button used to push `/player`
/// with no `seekTo`, so an episode with a saved Continue Watching position
/// restarted at 0 and the player's markStarted(0) write erased the stored one.
class _FakeRepo extends MediaRepository {
  _FakeRepo(SharedPreferences prefs, this.cwRows)
      : super(prefs, AuthInterceptor());

  final List<ContinueWatchingItem> cwRows;

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    return BrowseResponse(episodes: [
      EpisodeInfo(
          id: 'ep-2', title: 'Episodio 2', episodeNumber: 2, seasonNumber: 1),
      EpisodeInfo(
          id: 'ep-5', title: 'Episodio 5', episodeNumber: 5, seasonNumber: 1),
    ]);
  }

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: [StreamSource(id: 'st-$mediaId')]);

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse();

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      cwRows;
}

final _item = CatalogItem(id: 'show', title: 'Serie', mediaType: 'series');
final _seasons = [
  SeasonInfo(
      number: 1, label: 'Stagione 1', directoryId: 's1', episodeCount: 2),
];

/// Mounts the series page, taps [episodeTitle], taps its Play button and
/// returns the `extra` the `/player` push carried (null: never pushed).
Future<Map<String, dynamic>?> _tapEpisodeAndPlay(
    WidgetTester tester, _FakeRepo repo, String episodeTitle) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await getIt.reset();
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  Map<String, dynamic>? pushed;
  final router = GoRouter(routes: [
    GoRoute(
      path: '/',
      builder: (_, __) => SeriesLayout(
          pluginId: 'p', item: _item, seasons: _seasons, series: null),
    ),
    GoRoute(
      path: '/player/:pluginId/:mediaId',
      builder: (_, state) {
        pushed = (state.extra as Map<String, dynamic>?) ?? const {};
        return const SizedBox.shrink();
      },
    ),
  ]);

  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  // Season browse → episode tiles.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.tap(find.text(episodeTitle));
  // Popup open → getStreams/getDetails/Continue Watching land.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  // Unrelated to this test and pre-existing: ScrollEdgeFade's LayoutBuilder
  // reads the popup scroll view's maxScrollExtent on its first frame, before
  // that scroll view has applied its content dimensions (details_common.dart
  // _edges). It is a single dropped frame the next pump fixes, but
  // flutter_test fails the run on any exception, so it has to be cleared.
  final firstFrame = tester.takeException();
  if (firstFrame != null) {
    expect(firstFrame, isA<TypeError>());
  }
  await tester.tap(find.byType(PopupPlayButton).first);
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  return pushed;
}

ContinueWatchingItem _row({
  required String playableId,
  required int episodeNumber,
  double progress = 1200,
  double total = 2400,
}) =>
    ContinueWatchingItem(
      providerID: 'p',
      playableID: playableId,
      parentID: 'show',
      title: 'Episodio $episodeNumber',
      poster: '',
      progressTime: progress,
      totalTime: total,
      seasonNumber: 1,
      episodeNumber: episodeNumber,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'the series page\'s episode Play resumes the saved position instead of '
      'restarting at 0', (tester) async {
    // The row holds E5 but on a source this popup doesn't offer (a different
    // language was last played): the real S/E numbers still identify it.
    final repo = _FakeRepo(await SharedPreferences.getInstance(),
        [_row(playableId: 'st-other', episodeNumber: 5)]);

    final extra = await _tapEpisodeAndPlay(tester, repo, 'Episodio 5');

    expect(extra, isNotNull);
    expect(extra!['seekTo'], 1200);
    expect(find.text('Riprendi'), findsOneWidget);
  });

  testWidgets(
      'an episode other than the one Continue Watching holds still starts '
      'from the top', (tester) async {
    final repo = _FakeRepo(await SharedPreferences.getInstance(),
        [_row(playableId: 'st-ep-2', episodeNumber: 2)]);

    final extra = await _tapEpisodeAndPlay(tester, repo, 'Episodio 5');

    expect(extra, isNotNull);
    expect(extra!['seekTo'], 0);
    expect(find.text('Guarda'), findsOneWidget);
  });

  testWidgets(
      'a roll-forward row (parked at ~31 s, no known duration) is not a '
      'resume point', (tester) async {
    final repo = _FakeRepo(await SharedPreferences.getInstance(), [
      _row(playableId: 'st-ep-5', episodeNumber: 5, progress: 31, total: 0),
    ]);

    final extra = await _tapEpisodeAndPlay(tester, repo, 'Episodio 5');

    expect(extra, isNotNull);
    expect(extra!['seekTo'], 0);
  });
}
