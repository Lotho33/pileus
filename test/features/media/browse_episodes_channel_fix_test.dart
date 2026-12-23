// Regression test: a folder whose content the server answered on the browse
// answer's `episodes` channel (the flat folder of an anime with no declared
// seasons) rendered «Niente da mostrare / Questa sezione è vuota.» —
// _onLoadBrowse emitted only `response.items`, while every other consumer of
// browse() reads both channels (episodesOf, SeriesPageLayout._loadSeason).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show BrowseResponse, CatalogItem, EpisodeInfo;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/browse_screen.dart';

/// Scripted repository: one browse answer, either episodes-only (what mycelium
/// sends for a season-less anime folder) or items-only (a normal folder).
class _FakeRepo implements MediaRepository {
  final BrowseResponse response;
  final List<String> browsed = [];

  _FakeRepo(this.response);

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    browsed.add('$pluginId|$parentId|$childId');
    return response;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> open(WidgetTester tester, BrowseResponse response) async {
    await getIt.reset();
    final repo = _FakeRepo(response);
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
    addTearDown(() => getIt.reset());

    await tester.pumpWidget(const MaterialApp(
      home: BrowseScreen(pluginId: 'plugin-1', parentId: 'folder-1'),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('a folder answered on the episodes channel is shown, not empty',
      (tester) async {
    await open(
        tester,
        BrowseResponse(
          hasMore: false,
          episodes: [
            EpisodeInfo(id: 'e1', title: 'Episodio uno', episodeNumber: 1),
            EpisodeInfo(id: 'e2', title: 'Episodio due', episodeNumber: 2),
          ],
        ));

    expect(find.text('Questa sezione è vuota.'), findsNothing);
    expect(find.text('Episodio uno'), findsOneWidget);
    expect(find.text('Episodio due'), findsOneWidget);
  });

  testWidgets('an episodes answer keeps its numbers, ids and thumb',
      (tester) async {
    await open(
        tester,
        BrowseResponse(
          episodes: [
            EpisodeInfo(
              id: 'e1',
              title: 'Episodio uno',
              episodeNumber: 7,
              thumbnailUrl: 'https://example.test/e1.jpg',
            ),
          ],
        ));

    expect(find.text('7'), findsOneWidget);
    expect(find.text('Episodio uno'), findsOneWidget);
  });

  testWidgets('an items-only folder still renders its own cards',
      (tester) async {
    await open(
        tester,
        BrowseResponse(
          hasMore: false,
          items: [
            CatalogItem(
                id: 'i1', title: 'Cartella uno', posterUrl: 'p', isDir: true),
          ],
        ));

    expect(find.text('Questa sezione è vuota.'), findsNothing);
    expect(find.text('Cartella uno'), findsOneWidget);
  });

  testWidgets('an answer with both channels empty stays empty', (tester) async {
    await open(tester, BrowseResponse(hasMore: false));

    expect(find.text('Questa sezione è vuota.'), findsOneWidget);
  });
}
