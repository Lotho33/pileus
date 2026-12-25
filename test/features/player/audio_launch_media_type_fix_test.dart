// Regression test: a music item reached the player without `mediaType`, so
// PlaybackArgs.isAudio stayed false and the album opened on the black video
// surface instead of its artwork (playback_screen/view.dart,
// mobile_playback_screen.dart) while the audio played.
//
// Two launch paths dropped the key: the plugin's catalog grid on TV
// (browse_screen.dart, both the episode-list tile and the poster grid) and
// every Continue Watching resume (continue_watching_launch.dart — the stored
// row has no media-type column, so the extra can only carry it when the
// launching screen still holds the catalog item).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show BrowseResponse, CatalogItem;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/browse_screen.dart';
import 'package:pileus/features/player/continue_watching_launch.dart';
import 'package:pileus/features/player/models/playback_args.dart';
import 'package:pileus/shared/widgets/media_catalog_card.dart';

/// Scripted repository: one browse answer, nothing else is called.
class _FakeRepo implements MediaRepository {
  final BrowseResponse response;

  _FakeRepo(this.response);

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    return response;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ContinueWatchingItem _cwItem() => const ContinueWatchingItem(
      providerID: 'music-plugin',
      playableID: 'stream-1',
      parentID: '',
      title: 'Album uno',
      poster: 'https://example.test/album.jpg',
      progressTime: 300,
      totalTime: 1800,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Mounts BrowseScreen over a router that records the `extra` of every
  /// push to /player, and returns that list.
  Future<List<Map<String, dynamic>>> openBrowse(
      WidgetTester tester, BrowseResponse response) async {
    await getIt.reset();
    final repo = _FakeRepo(response);
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
    addTearDown(() => getIt.reset());

    final pushed = <Map<String, dynamic>>[];
    await tester.pumpWidget(MaterialApp.router(
      routerConfig: GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, __) =>
                const BrowseScreen(pluginId: 'plugin-1', parentId: 'folder-1'),
          ),
          GoRoute(
            path: '/player/:pluginId/:mediaId',
            builder: (_, state) {
              pushed.add(
                  (state.extra as Map?)?.cast<String, dynamic>() ??
                      const <String, dynamic>{});
              return const Text('PLAYER');
            },
          ),
        ],
      ),
    ));
    await tester.pumpAndSettle();
    return pushed;
  }

  /// TapGuard swallows any tap landing within 350 ms of the previous one, and
  /// the clock it reads is the real one: let it pass between tests so a tap
  /// here is never the swallowed one.
  Future<void> pastTapGuard(WidgetTester tester) => tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)));

  test('a resume keeps the media type of the item it came from', () {
    final extra =
        continueWatchingPlayerExtra(_cwItem(), mediaType: 'music');

    expect(extra['mediaType'], 'music');
    final args = PlaybackArgs.fromExtra(extra,
        pluginId: 'music-plugin', mediaId: 'stream-1');
    expect(args.isAudio, isTrue);
    // The artwork the audio view draws comes from the same extra.
    expect(args.poster, 'https://example.test/album.jpg');
  });

  testWidgets('an album tapped in the plugin grid opens as audio',
      (tester) async {
    // Poster grid: the first item isn't a directory and has no episode
    // number, so _isEpisodeList() sends the answer to the grid.
    final pushed = await openBrowse(tester, BrowseResponse(items: [
      CatalogItem(id: 'album-1', title: 'Album uno', mediaType: 'music'),
    ]));
    await pastTapGuard(tester);

    // The card prints its title twice, so tap the card itself.
    await tester.tap(find.byType(MediaCatalogCard));
    await tester.pumpAndSettle();

    expect(find.text('PLAYER'), findsOneWidget);
    expect(pushed.single['mediaType'], 'music');
    expect(
        PlaybackArgs.fromExtra(pushed.single,
            pluginId: 'plugin-1', mediaId: 'album-1').isAudio,
        isTrue);
  });

  testWidgets('a music item in the episode list opens as audio',
      (tester) async {
    // Episode list: the first item has an episode number, so every row of
    // the answer is a _EpisodeTile.
    final pushed = await openBrowse(tester, BrowseResponse(items: [
      CatalogItem(
          id: 'ep-1',
          title: 'Episodio uno',
          mediaType: 'episode',
          episodeNumber: 1),
      CatalogItem(id: 'album-1', title: 'Album uno', mediaType: 'music'),
    ]));
    await pastTapGuard(tester);

    await tester.tap(find.text('Album uno'));
    await tester.pumpAndSettle();

    expect(find.text('PLAYER'), findsOneWidget);
    expect(pushed.single['mediaType'], 'music');
    expect(
        PlaybackArgs.fromExtra(pushed.single,
            pluginId: 'plugin-1', mediaId: 'album-1').isAudio,
        isTrue);
  });
}
