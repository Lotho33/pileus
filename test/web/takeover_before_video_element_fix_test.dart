@TestOn('browser')
library;

import 'dart:async';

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
import 'package:pileus/web/web_playback_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A [MediaRepository] whose every continue-watching write answers with
/// "this profile is now playing elsewhere" — the server's side of the
/// "One device playing per profile" contract. It counts the writes so the
/// test can tell a real take-over from a tracker that never saved anything.
class _TakenOverMediaRepository extends MediaRepository {
  _TakenOverMediaRepository(super.prefs, super.interceptor);

  int progressWrites = 0;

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
  }) async {
    progressWrites++;
    return ProgressResponse()
      ..playbackElsewhere = true
      ..playingOn = 'TV salotto';
  }

  @override
  void releasePlayback() {}
}

Widget _screen() => const MaterialApp(
      home: WebPlaybackScreen(
        pluginId: 'plugin-1',
        mediaId: 'media-1',
        // The Downloads route's extra (download_playback.dart): PlaybackBloc
        // answers this with PlaybackReady without any I/O at all, so _onReady
        // (and with it _markOpened's progress write) lands within a few
        // microtasks — before the <video> platform view exists.
        extra: {
          'directUrl': 'http://127.0.0.1:9/files/movie.mkv',
          'directUrlContainer': 'mkv',
        },
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _TakenOverMediaRepository repo;

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    repo = _TakenOverMediaRepository(prefs, getIt<AuthInterceptor>());
    getIt.registerSingleton<MediaRepository>(repo);
  });

  tearDown(() async {
    await getIt.reset();
  });

  // The bloc must be constructed inside the test body, not in setUp: its
  // StreamController is bound to the zone running the constructor, and a bloc
  // built in setUp schedules its emissions in the real zone, where the test's
  // FakeAsync never flushes them.
  void registerBloc() =>
      getIt.registerSingleton<PlaybackBloc>(PlaybackBloc(repo));

  testWidgets(
      'a take-over that lands before the <video> element exists must still '
      'show the "Riprendi qui" prompt', (tester) async {
    final uncaught = <Object>[];

    // A `late` field read from the tracker's callback throws in an async
    // microtask, which tester.takeException() never sees — so capture it in
    // the test's own zone instead.
    await Zone.current.fork(specification: ZoneSpecification(
      handleUncaughtError: (self, parent, zone, error, stack) {
        uncaught.add(error);
      },
    )).run(() async {
      registerBloc();
      await tester.pumpWidget(_screen());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    });

    // The launch write really went out, and the server answered it with
    // playbackElsewhere — the take-over path is the one under test.
    expect(repo.progressWrites, 1,
        reason: 'the opening progress write must have reached the repository');
    expect(uncaught, isEmpty,
        reason: 'the <video> platform view never got created in a widget '
            'test, so the take-over callback must not dereference it');
    expect(find.textContaining('Riproduzione spostata'), findsOneWidget,
        reason: 'the take-over prompt is the only affordance to resume '
            'playback on this device, and it must reach the screen even when '
            'the RPC answer arrives before the platform view');
    expect(find.text('Riprendi qui'), findsOneWidget);
  });
}
