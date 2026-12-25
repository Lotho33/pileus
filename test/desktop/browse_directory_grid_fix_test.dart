// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_details_screen.dart';
import 'package:pileus/desktop/widgets/desktop_card.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';

// A plugin folder: GetDetails answers with the bare `is_dir` item — no
// `series`, no `movie` — the shape `openCatalogItem()` routes to
// `/browse/<plugin>/<id>` for on every platform.
class _FolderRepo extends MediaRepository {
  _FolderRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  final List<String> browseParentIds = [];

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(
          item: CatalogItem(
              id: mediaId,
              title: 'Cartella',
              mediaType: 'standard',
              isDir: true));

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    browseParentIds.add(parentId);
    return BrowseResponse(items: [
      CatalogItem(id: 'child-1', title: 'Figlio 1'),
      CatalogItem(id: 'child-2', title: 'Figlio 2'),
    ]);
  }

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];
}

Future<_FolderRepo> _pumpFolder(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await getIt.reset();
  final repo = _FolderRepo(await SharedPreferences.getInstance());
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  await tester.pumpWidget(const MaterialApp(
    home: DesktopDetailsScreen(pluginId: 'p', mediaId: 'folder-1'),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return repo;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // The desktop card / hero / quick-info panel push '/browse/<plugin>/<id>'
  // for a directory item; on desktop that route builds DesktopDetailsScreen,
  // which only knew how to render a movie or a series. A folder therefore
  // landed on a movie page whose "Riproduci" resolved the folder id (never
  // playable) and whose contents were never fetched at all.
  testWidgets('a directory shows its own contents instead of a movie page',
      (tester) async {
    final repo = await _pumpFolder(tester);

    // The folder's children are fetched and on screen as cards.
    expect(repo.browseParentIds, contains('folder-1'));
    Finder card(String id) =>
        find.byWidgetPredicate((w) => w is DesktopCard && w.item.id == id);
    expect(card('child-1'), findsOneWidget);
    expect(card('child-2'), findsOneWidget);
    // Both the caption and the no-poster fallback carry the title.
    expect(find.text('Figlio 1'), findsWidgets);

    // No "Riproduci" on a folder: there is nothing to play, only children.
    expect(find.widgetWithText(FilledButton, 'Riproduci'), findsNothing);
    // The folder itself is still identified.
    expect(find.text('Cartella'), findsWidgets);

    await tester.pump(const Duration(seconds: 5));
  });
}
