// «Salta la sigla da solo» and «Prossimo episodio» in the phone and
// computer players (the rules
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
import 'package:pileus/desktop/desktop_playback_screen.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_playback_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Engine extends ChangeNotifier implements PlayerEngine {
  final opens = <Duration?>[];
  final seeks = <Duration>[];
  final positions = StreamController<Duration>.broadcast(sync: true);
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
    positions.add(position);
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
  Stream<Duration> get positionStream => positions.stream;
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

  Future<void> open(
      WidgetTester tester, Widget Function(Map<String, dynamic> extra) screen,
      {int? skipIntro, int? next, Map<String, Object> extra = const {}}) async {
    await settings.setSkipIntroSec(skipIntro);
    await settings.setNextEpisodeSec(next);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const Text('HOME'),
          routes: [
            GoRoute(
                path: 'play',
                builder: (_, s) => screen(s.extra! as Map<String, dynamic>))
          ],
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    unawaited(router.push('/play', extra: <String, dynamic>{
      'episodeList': const ['e1', 'e2'],
      'episodeTitles': const ['Uno', 'Due'],
      'episodeIndex': 0,
      ...extra,
    }));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> at(WidgetTester tester, num sec) async {
    engine.at(sec);
    await tester.pump();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  for (final (name, screen, desktop) in [
    (
      'phone',
      (Map<String, dynamic> x) =>
          MobilePlaybackScreen(pluginId: 'p', mediaId: 'e1', extra: x)
              as Widget,
      false
    ),
    (
      'computer',
      (Map<String, dynamic> x) =>
          DesktopPlaybackScreen(pluginId: 'p', mediaId: 'e1', extra: x)
              as Widget,
      true
    ),
  ]) {
    Future<void> back(WidgetTester tester) async {
      desktop
          ? await tester.sendKeyEvent(LogicalKeyboardKey.escape)
          : await tester.binding.handlePopRoute();
      await settle(tester);
    }

    group(name, () {
      testWidgets('the button counts, then the opening is skipped, once',
          (tester) async {
        await open(tester, screen, skipIntro: 5);
        await at(tester, 1);
        await at(tester, 10);
        expect(find.text('Salta sigla (5 s)'), findsOneWidget);
        await at(tester, 12);
        expect(find.text('Salta sigla (3 s)'), findsOneWidget);
        await at(tester, 15);
        expect(engine.seeks, [const Duration(seconds: 60)]);
        expect(find.textContaining('Salta sigla'), findsNothing);
        await at(tester, 60);
        await at(tester, 10);
        await at(tester, 13);
        await at(tester, 16);
        expect(find.text('Salta sigla'), findsOneWidget);
        expect(engine.seeks, hasLength(1));
        await close(tester);
      });

      testWidgets('Back stops the count only, the next one leaves',
          (tester) async {
        await open(tester, screen, skipIntro: 5);
        await at(tester, 1);
        await at(tester, 10);
        await back(tester);
        expect(find.text('Salta sigla'), findsOneWidget);
        await at(tester, 13);
        await at(tester, 16);
        expect(engine.seeks, isEmpty);
        await back(tester);
        expect(find.text('Salta sigla'), findsNothing);
        expect(find.text('HOME'), findsOneWidget);
        await close(tester);
      });

      testWidgets('closing the button stops it for that opening',
          (tester) async {
        await open(tester, screen, skipIntro: 5);
        await at(tester, 1);
        await at(tester, 10);
        await tester.tap(find.byIcon(Icons.close_rounded).last);
        await settle(tester);
        expect(find.textContaining('Salta sigla'), findsNothing);
        await at(tester, 13);
        await at(tester, 16);
        expect(engine.seeks, isEmpty);
        await close(tester);
      });

      testWidgets('«Subito»: skipped with the button never shown',
          (tester) async {
        await open(tester, screen, skipIntro: 0);
        await at(tester, 1);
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

      testWidgets('chosen seconds for the next episode', (tester) async {
        await open(tester, screen, next: 10);
        await at(tester, 1);
        await at(tester, 1185);
        expect(find.textContaining('Prossimo episodio in'), findsNothing);
        await at(tester, 1190);
        expect(find.text('Prossimo episodio in 10s'), findsOneWidget);
        await at(tester, 1200);
        await settle(tester);
        expect(_Bloc.seen, ['e2-s']);
        await close(tester);
      });

      testWidgets('«Mai da solo»: held on the last picture, Play goes on',
          (tester) async {
        await open(tester, screen, next: -1);
        await at(tester, 1);
        await at(tester, 1180);
        expect(find.text('Prossimo episodio'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.close_rounded).last);
        await settle(tester);
        expect(find.text('Prossimo episodio'), findsNothing);
        await at(tester, 1200);
        expect(engine.playing, isFalse);
        expect(find.text('Prossimo episodio'), findsOneWidget);
        await tester.pump(const Duration(seconds: 20));
        expect(_Bloc.seen, isEmpty);
        if (desktop) {
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
        } else {
          // The controls hid themselves meanwhile.
          await tester.tapAt(const Offset(300, 200));
          await settle(tester);
          tester
              .widget<IconButton>(find.widgetWithIcon(
                  IconButton, Icons.play_circle_fill_rounded))
              .onPressed!();
        }
        await settle(tester);
        expect(engine.plays, 0, reason: 'it would start the file over');
        expect(_Bloc.seen, ['e2-s']);
        await close(tester);
      });

      testWidgets('a song ignores both', (tester) async {
        await open(tester, screen,
            skipIntro: 0, next: -1, extra: const {'mediaType': 'music'});
        await at(tester, 1);
        await at(tester, 10);
        expect(engine.seeks, isEmpty);
        await at(tester, 1185);
        expect(find.text('Prossimo episodio in 15s'), findsOneWidget);
        await close(tester);
      });
    });
  }
}
