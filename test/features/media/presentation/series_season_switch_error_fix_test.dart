// Regression test: switching to a season whose browse FAILS left the
// previous season's episodes on screen under the new season's label.
// _loadSeason's catch reset _prevEpisodes/_loadingEpisodes but never
// _episodes, so the header read «Stagione 2  ·  2 ep.» over the two S1
// tiles and every tile handed the popup the new seasonIndex with the old
// season's ids ("next" past the last episode then jumped to S3). No error
// text and no «Riprova» either: the empty state is only reached when the
// list is empty, which is exactly what a failed load fails to do.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show BrowseResponse, SeasonInfo;
import 'package:pileus/core/grpc/generated/media.pb.dart'
    show CatalogItem, EpisodeInfo;
import 'package:pileus/features/media/data/media_repository.dart'
    show MediaRepository;
import 'package:pileus/features/media/presentation/widgets/series_page_layout.dart'
    show SeriesLayout;

/// Two seasons: S1's directory answers with two episodes, S2's throws
/// UNAVAILABLE — the transient case (plugin listing empty seasons, a
/// directory added server-side after GetDetails) the report describes.
class _FakeRepo implements MediaRepository {
  final List<String> browsed = [];

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    browsed.add(parentId);
    if (parentId == 'dir-2') {
      throw const GrpcError.unavailable('season 2 directory failed');
    }
    return BrowseResponse(episodes: [
      EpisodeInfo(id: 'ep-1a', title: 'Ep 1A', episodeNumber: 1),
      EpisodeInfo(id: 'ep-1b', title: 'Ep 1B', episodeNumber: 2),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUp(() {
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
  });

  tearDown(() async => getIt.reset());

  // Enough pumps for the browse futures to resolve without pumpAndSettle:
  // the episode list shows an infinite PileusSpinner while loading.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: SeriesLayout(
        pluginId: 'plugin-1',
        item: CatalogItem(id: 'item-1', title: 'Serie'),
        seasons: [
          SeasonInfo(number: 1, label: 'Stagione 1', directoryId: 'dir-1'),
          SeasonInfo(number: 2, label: 'Stagione 2', directoryId: 'dir-2'),
        ],
        series: null,
      ),
    ));
    await settle(tester);
  }

  testWidgets('S1 loads: the season header counts its own episodes',
      (tester) async {
    await open(tester);

    expect(repo.browsed, ['dir-1']);
    expect(find.text('Ep 1A'), findsOneWidget);
    expect(find.text('Stagione 1  ·  2 ep.'), findsOneWidget);
  });

  testWidgets('a failed S2 load does not leave S1\'s episodes labelled S2',
      (tester) async {
    await open(tester);

    await tester.tap(find.text('Stagione 2'));
    await settle(tester);

    expect(repo.browsed, ['dir-1', 'dir-2']);
    // The stale S1 list must be gone, not shown under the new season.
    expect(find.text('Ep 1A'), findsNothing);
    expect(find.text('Ep 1B'), findsNothing);
    expect(find.text('Stagione 2  ·  2 ep.'), findsNothing);
    // ...and the user gets a way forward instead of a dead end.
    expect(find.text('Riprova'), findsOneWidget);
  });

  testWidgets('«Riprova» re-issues the failed season\'s browse',
      (tester) async {
    await open(tester);
    await tester.tap(find.text('Stagione 2'));
    await settle(tester);

    await tester.tap(find.text('Riprova'));
    await settle(tester);

    expect(repo.browsed, ['dir-1', 'dir-2', 'dir-2']);
  });

  testWidgets('a season that answers replaces the list (control)',
      (tester) async {
    // Same widget, but S2's directory answers: the swap must still happen.
    getIt.unregister<MediaRepository>();
    getIt.registerSingleton<MediaRepository>(_AnsweringRepo());
    await open(tester);

    await tester.tap(find.text('Stagione 2'));
    await settle(tester);

    expect(find.text('Ep 2A'), findsOneWidget);
    expect(find.text('Ep 1A'), findsNothing);
    expect(find.text('Stagione 2  ·  1 ep.'), findsOneWidget);
    expect(find.text('Riprova'), findsNothing);
  });
}

/// S2 answers with one episode of its own.
class _AnsweringRepo implements MediaRepository {
  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    if (parentId == 'dir-2') {
      return BrowseResponse(episodes: [
        EpisodeInfo(id: 'ep-2a', title: 'Ep 2A', episodeNumber: 1)
      ]);
    }
    return BrowseResponse(episodes: [
      EpisodeInfo(id: 'ep-1a', title: 'Ep 1A', episodeNumber: 1),
      EpisodeInfo(id: 'ep-1b', title: 'Ep 1B', episodeNumber: 2),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
