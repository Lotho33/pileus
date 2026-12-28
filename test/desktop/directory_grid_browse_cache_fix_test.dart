// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/desktop/desktop_details_screen.dart';
import 'package:pileus/desktop/widgets/desktop_card.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';

// A real MediaRepository (so its browse cache is the one under test) in front
// of a counting client: the RPC count is what the user pays for.
class _CountingServer implements MediaGrpcClient {
  int browseCalls = 0;
  final List<String> browseParentIds = [];

  @override
  Future<DetailsResponse> getDetails(DetailsRequest request,
          {bool urgent = false}) async =>
      DetailsResponse(
          item: CatalogItem(
              id: request.mediaId,
              title: 'Cartella',
              mediaType: 'standard',
              isDir: true));

  @override
  Future<BrowseResponse> browse(BrowseRequest request) {
    browseCalls++;
    browseParentIds.add(request.parentId);
    return Future.value(BrowseResponse(items: [
      CatalogItem(id: 'child-1', title: 'Figlio 1'),
      CatalogItem(id: 'child-2', title: 'Figlio 2'),
    ]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _setUp(_CountingServer server) async {
  SharedPreferences.setMockInitialValues({});
  await getIt.reset();
  getIt.registerSingleton<MediaGrpcClient>(server);
  getIt.registerSingleton<MediaRepository>(MediaRepository(
      await SharedPreferences.getInstance(), AuthInterceptor()));
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
}

Widget _folderPage() => const MaterialApp(
      home: DesktopDetailsScreen(pluginId: 'p', mediaId: 'folder-1'),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    await getIt.reset();
  });

  // Regression: the folder grid browsed without `cache: true` — the only
  // Browse() consumer of this page that does not (its siblings pass it: the
  // Play button and the seasons grid). MediaRepository.browse with
  // cache: false returns straight away, never reads nor populates the 3-minute
  // _browseCache, so going back into a folder just opened refired the RPC and
  // put the spinner back on screen for the whole plugin round trip.
  testWidgets('reopening a folder serves its contents from the browse cache',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    final server = _CountingServer();
    await _setUp(server);
    addTearDown(tester.view.reset);

    // First open: one RPC, children on screen.
    await tester.pumpWidget(_folderPage());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    Finder card(String id) =>
        find.byWidgetPredicate((w) => w is DesktopCard && w.item.id == id);
    expect(card('child-1'), findsOneWidget);
    expect(server.browseParentIds, ['folder-1']);
    expect(server.browseCalls, 1);

    // Back out (the user goes back to reread a title or open a sibling),
    // then open the very same folder again a few seconds later.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(_folderPage());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(server.browseCalls, 1,
        reason: 'la cartella identica riaperta entro il TTL della cache del '
            'repository deve essere servita da lì, non rifare la Browse RPC');
    // And the grid really is drawn from that cached answer.
    expect(card('child-1'), findsOneWidget);
    expect(card('child-2'), findsOneWidget);
    expect(find.text('Figlio 1'), findsWidgets);

    await tester.pump(const Duration(seconds: 5));
  });
}
