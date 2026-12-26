// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_router.dart';

/// Records the id the route handed to the screen: it is the id the screen
/// then asks the server for, so a router that mangles it asks for another
/// item than the card the user tapped.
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
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse();

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: [StreamSource(id: 'st-1')]);

  @override
  Future<ProgressResponse?> updateProgress({
    required String pluginId,
    required String mediaId,
    required Duration position,
    Duration totalDuration = Duration.zero,
    String parentId = '',
    String title = '',
    String showTitle = '',
    String poster = '',
    double rating = 0.0,
    List<String> genres = const [],
    String plot = '',
    int year = 0,
    int seasonNumber = 0,
    int episodeNumber = 0,
    bool queueOffline = true,
    bool replay = false,
  }) async =>
      null;

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];

  @override
  void releasePlayback() {}
}

/// Boots the real [mobileRouter] past the auth guard at a phone size, on
/// [location]. The location is set before the first frame because the
/// router's own `initialLocation` is `/splash`, whose screen needs a real
/// `AuthBloc` this probe does not have.
Future<_RecordingRepo> _pumpMobileRouter(WidgetTester tester, String location,
    {Object? extra}) async {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await getIt.reset();
  getIt.registerSingleton<SharedPreferences>(prefs);
  final auth = AuthInterceptor()..setCredentials('a.b.c', 'profile-1');
  getIt.registerSingleton<AuthInterceptor>(auth);
  final repo = _RecordingRepo(prefs);
  getIt.registerSingleton<MediaRepository>(repo);
  getIt.registerSingleton(SettingsRepository(prefs, auth, (_, __) async {}));
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
  // Built in the test's own zone, not in setUp: a bloc constructed elsewhere
  // schedules its emissions where the test's FakeAsync never flushes them.
  getIt.registerLazySingleton<PlaybackBloc>(() => PlaybackBloc(repo));
  addTearDown(getIt.reset);

  mobileRouter.go(location, extra: extra);
  await tester.pumpWidget(MaterialApp.router(routerConfig: mobileRouter));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return repo;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // What open_catalog_item.dart / the CW rows push: the raw id
  // percent-encoded once, so go_router's single decode gives it back intact.
  testWidgets(
      'an id holding a % reaches the mobile details screen unaltered — '
      'go_router already decoded the segment once', (tester) async {
    const rawId = 'a%41b';
    final repo = await _pumpMobileRouter(
        tester, '/details/plug/${Uri.encodeComponent(rawId)}');

    expect(repo.detailIds, [rawId]);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'an id whose % is not a valid escape still builds the mobile details '
      'screen instead of throwing inside the route builder', (tester) async {
    const rawId = '50%off';
    final repo = await _pumpMobileRouter(
        tester, '/details/plug/${Uri.encodeComponent(rawId)}');

    expect(tester.takeException(), isNull);
    expect(repo.detailIds, [rawId]);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'a % id launches the mobile player instead of dying on the error page: '
      'the /player redirect decoded the segment a second time', (tester) async {
    // A stray % makes Uri.decodeComponent throw ArgumentError inside the
    // route's redirect, which go_router swallows into the errorBuilder.
    await _pumpMobileRouter(
        tester, '/player/plug/${Uri.encodeComponent('50%off')}',
        extra: const {
          'directUrl': 'http://127.0.0.1:9/files/movie.mkv',
          'directUrlContainer': 'mkv',
          'title': 'Film',
        });

    expect(find.text('Pagina non trovata'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
  });
}
