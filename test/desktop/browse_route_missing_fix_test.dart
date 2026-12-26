// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_router.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';

/// A generic folder: GetDetails answers with a bare directory item, no
/// series and no movie — the shape `openCatalogItem` routes to `/browse` for.
class _FolderRepo extends MediaRepository {
  _FolderRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(
          item: CatalogItem(id: mediaId, title: 'Cartella 42', mediaType: ''));

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // The desktop card / hero / quick-info panel all funnel a directory item
  // through the shared openCatalogItem(), which pushes
  // '/browse/<plugin>/<id>' on every platform. desktopRouter used to have no
  // such route, so the push landed on its errorBuilder — "Pagina non
  // trovata" + a Home button, with the folder's content unreachable.
  testWidgets('desktop router resolves /browse/:pluginId/:parentId',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await getIt.reset();
    getIt.registerSingleton<MediaRepository>(
        _FolderRepo(await SharedPreferences.getInstance()));
    getIt.registerSingleton(
        StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
    // authGuardRedirect sends every non-auth route to /splash without a
    // session.
    getIt.registerSingleton(
        AuthInterceptor()..setCredentials('a.b.c', 'profile-1'));
    addTearDown(getIt.reset);

    desktopRouter.go('/browse/plug-1/folder-42');
    await tester.pumpWidget(MaterialApp.router(routerConfig: desktopRouter));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Pagina non trovata'), findsNothing);
    expect(find.text('/browse/plug-1/folder-42'), findsNothing);
    // The folder is on screen, not a 404.
    expect(find.text('Cartella 42'), findsWidgets);

    await tester.pump(const Duration(seconds: 5));
  });
}
