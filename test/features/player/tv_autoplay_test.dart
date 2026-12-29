// «Salta la sigla da solo» and «Prossimo episodio» in the TV player (the rules
// themselves: autoplay_test.dart, next_episode_countdown_test.dart).
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    show DetailsResponse, StreamSource, StreamsResponse;
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/player/bloc/playback_event.dart';
import 'package:pileus/features/player/bloc/playback_state.dart';
import 'package:pileus/features/player/engine/player_engine.dart';
import 'package:pileus/features/player/presentation/playback_screen.dart';
import 'package:pileus/features/player/presentation/widgets/player_overlay.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Engine extends ChangeNotifier implements PlayerEngine {
  final opens = <Duration?>[];
  final seeks = <Duration>[];
  int plays = 0;
  @override
  Duration position = Duration.zero;
  @override
  bool playing = false;
  @override
  void Function(String message)? onError;
  @override
  VoidCallback? onVideoFrozen;

  @override
  Future<void> open(String url,
      {required Map<String, String> headers,
      Duration? startPosition,
      StreamFormat format = StreamFormat.auto}) async {
    opens.add(startPosition);
    // As the real ones: back to 0 until the new source reports.
    position = Duration.zero;
    notifyListeners();
  }

  void at(num sec) {
    playing = true;
    position = Duration(milliseconds: (sec * 1000).round());
    notifyListeners();
  }

  void fail(String message) {
    playing = false;
    notifyListeners();
    onError?.call(message);
  }

  @override
  Future<void> play() async {
    plays++;
    playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    playing = false;
    notifyListeners();
  }

  @override
  Future<void> playOrPause() => playing ? pause() : play();

  @override
  Future<void> initialize(PlayerSubtitleStyle s,
      {required bool isLive, required int bufferSeconds}) async {}
  // As on Android: paused, back at 0:00, that frame still on screen.
  @override
  Future<void> stop() async {
    playing = false;
    position = Duration.zero;
    notifyListeners();
  }

  @override
  Future<void> seek(Duration to) async => seeks.add(to);
  @override
  Future<void> setVolume(double percent) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  double get volume => 100;
  @override
  double get maxVolume => 100;
  @override
  double get speed => 1;
  @override
  Duration get duration => const Duration(minutes: 20);
  @override
  bool buffering = false;
  @override
  double get bufferedPercent => 0;
  @override
  Size? get videoSize => null;
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration> get durationStream => const Stream.empty();
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  List<MediaTrack> get audioTracks => const [];
  @override
  MediaTrack? get activeAudioTrack => null;
  @override
  List<MediaTrack> get subtitleTracks => const [];
  @override
  MediaTrack? get activeSubtitleTrack => null;
  @override
  List<MediaTrack> get videoTracks => const [];
  @override
  MediaTrack? get activeVideoTrack => null;
  @override
  Widget buildView() => const SizedBox.expand();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _skips = '[{"skipType":"op","interval":{"startTime":10,"endTime":60}}]';

/// Resolves at once; [seen] are the streams asked for.
class _Bloc extends Bloc<PlaybackEvent, PlaybackState> implements PlaybackBloc {
  static final seen = <String>[];
  _Bloc() : super(const PlaybackInitial()) {
    on<PlaybackEvent>((e, emit) {
      if (e is SelectStreamEvent) seen.add(e.streamId);
      emit(const ResolvingMediaStream());
      emit(const PlaybackReady(
          resolvedUrl: 'http://x/1.m3u8',
          httpHeaders: {},
          extra: {'skip_times': _skips},
          streamId: 's1'));
    });
  }
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Plugins extends Fake implements PluginBloc {
  @override
  void pausePolling() {}
  @override
  void resumePolling() {}
}

class _Repo extends Fake implements MediaRepository {
  @override
  void releasePlayback() {}
  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: [StreamSource(id: '$mediaId-s', label: 'HD')]);
  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse();
  @override
  dynamic noSuchMethod(Invocation i) => Completer<Never>().future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Engine engine;
  late SettingsRepository settings;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface'
            '.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
    SharedPreferences.setMockInitialValues({});
    _Bloc.seen.clear();
    final prefs = await SharedPreferences.getInstance();
    await getIt.reset();
    engine = _Engine();
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'p1'))
      ..registerSingleton<MediaRepository>(_Repo())
      ..registerSingleton<PluginBloc>(_Plugins())
      ..registerSingleton<SettingsRepository>(settings =
          SettingsRepository(prefs, getIt<AuthInterceptor>(), (_, __) async {}))
      ..registerFactory<PlaybackBloc>(() => _Bloc());
    PlayerEngine.createForTest = () => engine;
  });
  tearDown(() async {
    PlayerEngine.createForTest = null;
    await getIt.reset();
  });

  Future<void> open(WidgetTester tester,
      {int? skipIntro, int? next, Map<String, Object> extra = const {}}) async {
    await settings.setSkipIntroSec(skipIntro);
    await settings.setNextEpisodeSec(next);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp.router(
      routerConfig: GoRouter(
        initialLocation: '/',
        initialExtra: {
          'episodeList': const ['e1', 'e2'],
          'episodeTitles': const ['Uno', 'Due'],
          'episodeIndex': 0,
          ...extra,
        },
        routes: [
          GoRoute(
              path: '/',
              builder: (_, __) =>
                  const PlaybackScreen(pluginId: 'p', mediaId: 'e1')),
          GoRoute(path: '/home', builder: (_, __) => const Text('HOME')),
        ],
      ),
    ));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> at(WidgetTester tester, num sec) async {
    engine.at(sec);
    await tester.pump();
    await tester.pump();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    // Two Backs closer than this are one (back_dispatch.dart), on the clock.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tester.sendKeyEvent(k);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  }

  testWidgets('the button counts, then the opening is skipped', (tester) async {
    await open(tester, skipIntro: 5);
    await at(tester, 1);
    await at(tester, 10);
    expect(find.text('Salta sigla (5 s)'), findsOneWidget);
    await at(tester, 12);
    expect(find.text('Salta sigla (3 s)'), findsOneWidget);
    // A rebuffer holds the count.
    engine.buffering = true;
    await at(tester, 15.5);
    expect(engine.seeks, isEmpty);
    engine.buffering = false;
    await at(tester, 15.6);
    expect(engine.seeks, [const Duration(seconds: 60)]);
    expect(find.textContaining('Salta sigla'), findsNothing);
    // Back to it: the plain button, for good.
    await at(tester, 60);
    await at(tester, 10);
    await at(tester, 13);
    await at(tester, 16);
    expect(find.text('Salta sigla'), findsOneWidget);
    expect(engine.seeks, hasLength(1));
    await close(tester);
  });

  testWidgets('off as it comes: only the button', (tester) async {
    await open(tester);
    await at(tester, 1);
    for (var t = 10; t < 59; t += 2) {
      await at(tester, t);
      expect(find.text('Salta sigla'), findsOneWidget);
    }
    expect(engine.seeks, isEmpty);
    await close(tester);
  });

  testWidgets('Back stops the count only, even with the controls up',
      (tester) async {
    await open(tester, skipIntro: 5);
    await at(tester, 1);
    await at(tester, 10);
    tester.widget<PlayerOverlay>(find.byType(PlayerOverlay)).onActivity!();
    await tester.pump(const Duration(milliseconds: 400));
    bool shown() =>
        tester.widget<PlayerOverlay>(find.byType(PlayerOverlay)).active;
    expect(shown(), isTrue);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('Salta sigla'), findsOneWidget);
    expect(shown(), isTrue);
    await key(tester, LogicalKeyboardKey.escape);
    expect(shown(), isFalse);
    expect(find.text('HOME'), findsNothing);
    await at(tester, 13);
    await at(tester, 16);
    expect(engine.seeks, isEmpty);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('HOME'), findsOneWidget);
    await close(tester);
  });

  testWidgets('«Subito»: skipped with the button never shown', (tester) async {
    await open(tester, skipIntro: 0);
    await at(tester, 1);
    // Arrives while it rebuffers: no button for that moment either.
    engine.buffering = true;
    await at(tester, 10);
    expect(find.textContaining('Salta sigla'), findsNothing);
    expect(engine.seeks, isEmpty);
    engine.buffering = false;
    await at(tester, 10.2);
    expect(engine.seeks, [const Duration(seconds: 60)]);
    await at(tester, 10.4);
    expect(find.textContaining('Salta sigla'), findsNothing);
    await close(tester);
  });

  testWidgets('a resume past the opening is not lost to it', (tester) async {
    await open(tester, skipIntro: 0, extra: {'seekTo': 600});
    engine.seeks.clear();
    await at(tester, 0);
    await at(tester, 11);
    expect(engine.seeks.contains(const Duration(seconds: 60)), isFalse);
    await close(tester);
  });

  testWidgets('chosen seconds for the next episode', (tester) async {
    await open(tester, next: 10);
    await at(tester, 1);
    await at(tester, 1185);
    expect(find.textContaining('Prossimo episodio in'), findsNothing);
    await at(tester, 1190);
    expect(find.text('Prossimo episodio in 10s'), findsOneWidget);
    await at(tester, 1200);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(_Bloc.seen, ['e2-s']);
    await close(tester);
  });

  testWidgets('«Mai da solo»: held on the last picture, Play goes on',
      (tester) async {
    await open(tester, next: -1);
    await at(tester, 1);
    await at(tester, 1180);
    expect(find.text('Prossimo episodio'), findsOneWidget);
    // Closed: comes back at the end.
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('Prossimo episodio'), findsNothing);
    await at(tester, 1200);
    expect(engine.playing, isFalse);
    expect(find.text('Prossimo episodio'), findsOneWidget);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(_Bloc.seen, isEmpty);
    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(engine.plays, 0, reason: 'it would start the file over');
    expect(_Bloc.seen, ['e2-s']);
    await close(tester);
  });

  testWidgets('«Mai da solo»: Back leaves from the end', (tester) async {
    await open(tester, next: -1);
    await at(tester, 1);
    await at(tester, 1200);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('HOME'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a song ignores both', (tester) async {
    await open(tester,
        skipIntro: 0, next: -1, extra: const {'mediaType': 'music'});
    await at(tester, 1);
    await at(tester, 10);
    expect(engine.seeks, isEmpty);
    await at(tester, 1185);
    expect(find.text('Prossimo episodio in 15s'), findsOneWidget);
    await close(tester);
  });

  bool onBar(WidgetTester t) =>
      t.state<PlayerOverlayState>(find.byType(PlayerOverlay)).seekBarFocused;
  bool on(WidgetTester t, String label) =>
      Focus.of(t.element(find.text(label))).hasFocus;

  testWidgets('the button leaves focus on the seek bar until the controls go',
      (tester) async {
    await open(tester);
    await at(tester, 1);
    await at(tester, 100);
    final overlay = tester.widget<PlayerOverlay>(find.byType(PlayerOverlay));
    overlay.onActivity!();
    await tester.pump(const Duration(milliseconds: 400));
    tester.state<PlayerOverlayState>(find.byType(PlayerOverlay)).focusSeekBar();
    await tester.pump();
    expect(onBar(tester), isTrue);
    await at(tester, 50);
    expect(find.text('Salta sigla'), findsOneWidget);
    expect(onBar(tester), isTrue);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(on(tester, 'Salta sigla'), isTrue);
    await close(tester);
  });

  testWidgets('at the end «Mai da solo» takes focus even from the bar',
      (tester) async {
    await open(tester, next: -1);
    await at(tester, 1);
    tester.widget<PlayerOverlay>(find.byType(PlayerOverlay)).onActivity!();
    await tester.pump(const Duration(milliseconds: 400));
    tester.state<PlayerOverlayState>(find.byType(PlayerOverlay)).focusSeekBar();
    await tester.pump();
    await at(tester, 1180);
    expect(find.text('Prossimo episodio'), findsOneWidget);
    expect(onBar(tester), isTrue);
    await at(tester, 1200);
    expect(on(tester, 'Vai subito'), isTrue);
    await close(tester);
  });

  testWidgets('Up off the bar reaches the prompt right above, Down goes back',
      (tester) async {
    await open(tester);
    await at(tester, 1);
    Future<void> toBar() async {
      tester.widget<PlayerOverlay>(find.byType(PlayerOverlay)).onActivity!();
      await tester.pump(const Duration(milliseconds: 400));
      tester
          .state<PlayerOverlayState>(find.byType(PlayerOverlay))
          .focusSeekBar();
      await tester.pump();
    }

    for (final (sec, label) in [
      (50, 'Salta sigla'),
      (1190, 'Vai subito'),
    ]) {
      await at(tester, 100);
      await toBar();
      await at(tester, sec);
      expect(onBar(tester), isTrue, reason: '$label takes no focus itself');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(on(tester, label), isTrue, reason: label);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(onBar(tester), isTrue, reason: 'back from $label');
      // And from the row of buttons under the bar.
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(onBar(tester), isFalse);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(on(tester, label), isTrue, reason: label);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(onBar(tester), isTrue);
    }
    expect(_Bloc.seen, isEmpty);
    await close(tester);
  });
}
