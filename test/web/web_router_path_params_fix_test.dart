@TestOn('browser')
library;

// The web router is the only router whose routes reach the desktop/mobile
// flavors through `webResponsive`, and lib/web/* pulls in dart:js_interop,
// so this probe has to run on the browser platform.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/web/web_router.dart';

/// Records the stream id the details screen asks the server for, so the test
/// can compare it with the id the call site put in the URL.
class _RecordingRepo extends MediaRepository {
  _RecordingRepo(super.prefs, super.interceptor);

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

/// Boots the real [webRouter] past the auth guard at a desktop width, on
/// [location]. The location is set before the first frame because the
/// router's own `initialLocation` is `/splash`, whose screen needs a real
/// `AuthBloc` this probe does not have.
Future<_RecordingRepo> _pumpWebRouter(
    WidgetTester tester, String location) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  await getIt.reset();
  final auth = AuthInterceptor()..setCredentials('jwt', 'profile');
  getIt.registerSingleton<AuthInterceptor>(auth);
  final repo = _RecordingRepo(await SharedPreferences.getInstance(), auth);
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  webRouter.go(location);
  await tester.pumpWidget(MaterialApp.router(routerConfig: webRouter));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  // Long enough to drain the details screen's own deferred timers (the
  // metrics debounce), or the pending-timer invariant fails the test.
  await tester.pump(const Duration(seconds: 5));
  return repo;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'an id holding a % reaches the details screen unaltered — go_router '
      'already decoded the segment once', (tester) async {
    // What open_catalog_item.dart pushes: the raw id percent-encoded once.
    const rawId = 'a%41b';
    final repo = await _pumpWebRouter(
        tester, '/details/plug/${Uri.encodeComponent(rawId)}');

    expect(repo.detailIds, [rawId]);
  });

  testWidgets(
      'an id whose % is not a valid escape still builds the details '
      'screen instead of throwing inside the route builder', (tester) async {
    const rawId = '50%off';
    final repo = await _pumpWebRouter(
        tester, '/details/plug/${Uri.encodeComponent(rawId)}');

    expect(tester.takeException(), isNull);
    expect(repo.detailIds, [rawId]);
  });
}
