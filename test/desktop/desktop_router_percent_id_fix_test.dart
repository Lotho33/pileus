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

/// Records the id the route handed to the details screen: the id the screen
/// then asks the server for.
class _RecordingRepo extends MediaRepository {
  _RecordingRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  final List<String> detailIds = <String>[];

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
      {bool urgent = false, bool fresh = false}) async {
    detailIds.add(mediaId);
    return DetailsResponse(
        item: CatalogItem(id: mediaId, title: 'Film', mediaType: 'movie'));
  }

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];
}

/// Boots the real [desktopRouter] past the auth guard at a desktop size, on
/// [location]. The location is set before the first frame because the
/// router's own `initialLocation` is `/splash`, whose screen needs a real
/// `AuthBloc` this probe does not have.
Future<_RecordingRepo> _pumpDesktopRouter(
    WidgetTester tester, String location) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await getIt.reset();
  final repo = _RecordingRepo(prefs);
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  // authGuardRedirect sends every non-auth route to /splash without a session.
  getIt.registerSingleton(
      AuthInterceptor()..setCredentials('a.b.c', 'profile-1'));
  addTearDown(getIt.reset);

  desktopRouter.go(location);
  await tester.pumpWidget(MaterialApp.router(routerConfig: desktopRouter));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return repo;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // What openCatalogItem() pushes: the raw id percent-encoded once, so
  // go_router's single decode gives it back intact.
  testWidgets(
      'an id holding a % reaches the desktop details screen unaltered — '
      'go_router already decoded the segment once', (tester) async {
    const rawId = 'a%41b';
    final repo = await _pumpDesktopRouter(
        tester, '/details/plug-1/${Uri.encodeComponent(rawId)}');

    expect(repo.detailIds, [rawId]);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a directory id holding a % survives /browse too',
      (tester) async {
    const rawId = 'a%41b';
    final repo = await _pumpDesktopRouter(
        tester, '/browse/plug-1/${Uri.encodeComponent(rawId)}');

    expect(repo.detailIds, [rawId]);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'an id whose % is not a valid escape still builds the desktop details '
      'screen instead of throwing inside the route builder', (tester) async {
    const rawId = '50%off';
    final repo = await _pumpDesktopRouter(
        tester, '/details/plug-1/${Uri.encodeComponent(rawId)}');

    expect(tester.takeException(), isNull);
    expect(repo.detailIds, [rawId]);

    await tester.pump(const Duration(seconds: 5));
  });
}
