@TestOn('browser')
library;

// The player's Scaffold hosts a PopupMenuButton, so the test needs a
// MaterialApp (MaterialLocalizations). The SDK deprecates the whole
// material.dart façade in favour of material_ui — every widget test in this
// repo still builds on it, hence the local suppression.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show ProgressResponse, StreamsResponse;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/player/bloc/playback_state.dart';
import 'package:pileus/web/web_playback_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A [MediaRepository] with every network call stubbed out: the web player
/// resolves `getIt<MediaRepository>()` itself (continue-watching writes, the
/// lease release on dispose), and without these overrides the test would fail
/// on "MediaGrpcClient is not registered" instead of on the player's own
/// behaviour.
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

Widget _screen() => const MaterialApp(
      home: WebPlaybackScreen(
        pluginId: 'plugin-1',
        mediaId: 'media-1',
        // The Downloads route's extra (download_playback.dart): PlaybackBloc
        // answers this with PlaybackReady without any I/O at all.
        extra: {
          'directUrl': 'http://127.0.0.1:9/files/movie.mkv',
          'directUrlContainer': 'mkv',
        },
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _OfflineMediaRepository repo;

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    repo = _OfflineMediaRepository(prefs, getIt<AuthInterceptor>());
    getIt.registerSingleton<MediaRepository>(repo);
  });

  tearDown(() async {
    await getIt.reset();
  });

  // The bloc must be constructed inside the test body, not in setUp: its
  // StreamController is bound to the zone running the constructor, and a bloc
  // built in setUp schedules its emissions in the real zone, where the test's
  // FakeAsync never flushes them — the BlocListener would silently never run
  // and both tests below would pass vacuously.
  void registerBloc() =>
      getIt.registerSingleton<PlaybackBloc>(PlaybackBloc(repo));

  testWidgets(
      'PlaybackReady before the <video> platform view exists must not throw',
      (tester) async {
    registerBloc();
    await tester.pumpWidget(_screen());
    // BlocProvider.create dispatches UseDirectUrlEvent, PlaybackBloc answers
    // it with PlaybackReady with no I/O, so the BlocListener fires within a
    // few microtasks — while the <video> platform view needs a
    // SystemChannels.platform_views round trip that never completes under the
    // test binding, so onElementCreated cannot run. Every pump below gives
    // _onReady (and therefore _attachSource) its chance to dereference the
    // not-yet-assigned `late _video`.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(getIt<PlaybackBloc>().state, isA<PlaybackReady>(),
        reason: 'the reported path must really have been exercised');
    expect(tester.takeException(), isNull,
        reason: 'the player must survive a PlaybackReady that arrives before '
            'the <video> element exists');
  });

  testWidgets('leaving the screen before the <video> exists must not throw',
      (tester) async {
    registerBloc();
    await tester.pumpWidget(_screen());
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull,
        reason: 'dispose() must tear the player down cleanly even when the '
            '<video> element was never created');
  });
}
