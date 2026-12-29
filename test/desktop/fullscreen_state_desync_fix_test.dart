// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show ProgressResponse, StreamsResponse;
import 'package:pileus/desktop/desktop_playback_screen.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';

/// Every window call the player makes goes through window_manager's own
/// channel (package:window_manager 0.5.2, lib/src/window_manager.dart:43).
const MethodChannel _wmChannel = MethodChannel('window_manager');

/// The window as the plugin sees it. It starts fullscreen because the app
/// launches that way (main.dart's `waitUntilReadyToShow` with
/// `WindowOptions(fullScreen: true)`), and `setFullScreen` is only recorded:
/// window_manager reports onWindowEnterFullScreen/onWindowLeaveFullScreen on
/// a change the *OS* announces, so a setFullScreen on a window that is already
/// in that state emits nothing at all — which is exactly the situation the
/// player's own `_fullscreen` flag cannot see.
class _FakeWindow {
  _FakeWindow({this.fullScreen = true});

  bool fullScreen;

  /// Every `setFullScreen` argument, in order.
  final List<bool> requested = [];

  Future<bool?> handle(MethodCall call) async {
    switch (call.method) {
      case 'isFullScreen':
        return fullScreen;
      case 'setFullScreen':
        requested.add(call.arguments['isFullScreen'] as bool);
        fullScreen = call.arguments['isFullScreen'] as bool;
        return null;
      default:
        return null;
    }
  }
}

/// The player resolves `getIt<MediaRepository>()` itself (continue-watching
/// writes, the lease release on dispose); without these overrides the test
/// would fail on "MediaGrpcClient is not registered" instead of on the
/// player's own behaviour.
class _OfflineMediaRepository extends MediaRepository {
  _OfflineMediaRepository(super.prefs, super.interceptor);

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse();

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
  void releasePlayback() {}
}

/// Mounts the desktop player on a real route (so its `_exit()` — which falls
/// back to `context.go('/home')` when there is nothing to pop — lands on the
/// placeholder instead of throwing), with the window in the given state.
Future<_FakeWindow> _mount(WidgetTester tester,
    {bool windowFullScreen = true}) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final interceptor = AuthInterceptor();
  await getIt.reset();
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerSingleton<AuthInterceptor>(interceptor);
  getIt.registerSingleton<SettingsRepository>(
      SettingsRepository(prefs, interceptor, (_, __) async {}));
  final repo = _OfflineMediaRepository(prefs, interceptor);
  getIt.registerSingleton<MediaRepository>(repo);
  // The player brackets the home's 30s plugin poll (pausePolling in initState,
  // resumePolling in dispose), so the container has to hold one — as it always
  // does in production (core/di/injection.dart). Nothing loads here, so it
  // never arms a timer.
  getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
  // Built in the test's own zone, not in setUp: a bloc constructed elsewhere
  // schedules its emissions where the test's FakeAsync never flushes them
  // (same note as test/web/playback_video_ready_fix_test.dart).
  getIt.registerSingleton<PlaybackBloc>(PlaybackBloc(repo));

  final window = _FakeWindow(fullScreen: windowFullScreen);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_wmChannel, window.handle);
  addTearDown(() => messenger.setMockMethodCallHandler(_wmChannel, null));

  final router = GoRouter(
    initialLocation: '/player',
    routes: [
      GoRoute(
        path: '/player',
        builder: (_, __) => const DesktopPlaybackScreen(
          pluginId: 'plugin-1',
          mediaId: 'media-1',
          // PlaybackBloc answers UseDirectUrlEvent with PlaybackReady and no
          // I/O at all.
          extra: {
            'directUrl': 'http://127.0.0.1:9/files/movie.mkv',
            'directUrlContainer': 'mkv',
            'title': 'Film',
          },
        ),
      ),
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Text('home placeholder')),
      ),
    ],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  // The bloc emission, the route transition and the screen's own post-frame
  // work all need a few turns.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
  return window;
}

Finder get _player => find.text('Film');

/// Takes the tree down while the container is still populated: the player's
/// dispose() resolves `getIt<MediaRepository>()` (the prefetcher), and the
/// container is only reset by the next _mount.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'F on a window that is already fullscreen leaves fullscreen in one '
      'press', (tester) async {
    final window = await _mount(tester);
    expect(_player, findsOneWidget,
        reason: 'the reported path must really have been exercised');

    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // The window was fullscreen since launch, so the one press the user makes
    // has to be the one that leaves it. Before the fix the player's flag
    // started at false, the flip asked for `true` — a no-op on an
    // already-fullscreen window that reports no event back, leaving the flag
    // as the only "truth" and the real window untouched.
    expect(window.requested, [false]);
    expect(window.fullScreen, isFalse);
    await _unmount(tester);
  });

  testWidgets('the first Esc leaves fullscreen instead of closing the player',
      (tester) async {
    final window = await _mount(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Esc is a chain (info → tracks → fullscreen → exit); with a desynced
    // flag the fullscreen step was skipped and the player closed instead.
    expect(window.requested, [false]);
    expect(_player, findsOneWidget,
        reason: 'Esc must not close the player while the window is fullscreen');
    await _unmount(tester);
  });

  testWidgets(
      'leaving the player without ever toggling leaves the app window '
      'fullscreen', (tester) async {
    final window = await _mount(tester);

    await _unmount(tester);

    // The app's own launch-time fullscreen is not the player's to undo: only
    // a toggle made inside the player may be reverted on dispose.
    expect(window.requested, isEmpty);
    expect(window.fullScreen, isTrue);
  });
}
