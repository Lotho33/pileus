// The TV player stayed on "Stream non disponibile" for good when a source
// dropped mid-film, even once the source was back: only "Riprova" on the
// remote got it going, while the phone player goes on by itself
// (playback_auto_retry.dart). This mounts the real TV screen on a fake engine.
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/player/bloc/playback_event.dart';
import 'package:pileus/features/player/bloc/playback_state.dart';
import 'package:pileus/features/player/engine/player_engine.dart';
import 'package:pileus/features/player/presentation/playback_screen.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/shared/widgets/pileus_spinner.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Engine extends ChangeNotifier implements PlayerEngine {
  final opens = <Duration?>[];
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

  void at(int sec) {
    playing = true;
    position = Duration(seconds: sec);
    notifyListeners();
  }

  void fail(String message) {
    playing = false;
    notifyListeners();
    onError?.call(message);
  }

  @override
  Future<void> play() async {
    playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    playing = false;
    notifyListeners();
  }

  @override
  Future<void> initialize(PlayerSubtitleStyle s,
      {required bool isLive, required int bufferSeconds}) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration to) async {}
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
  Duration get duration => const Duration(hours: 2);
  @override
  bool get buffering => false;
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

/// Resolves at once, or fails while the source is [down].
class _Bloc extends Bloc<PlaybackEvent, PlaybackState> implements PlaybackBloc {
  bool down = false;
  final asked = <PlaybackEvent>[];
  _Bloc() : super(const PlaybackInitial()) {
    on<PlaybackEvent>((e, emit) {
      asked.add(e);
      emit(const ResolvingMediaStream());
      emit(down
          ? const PlaybackFailed('La sorgente non risponde')
          : const PlaybackReady(
              resolvedUrl: 'http://x/film.m3u8',
              httpHeaders: {},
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

/// Nothing here matters to the retry: no call ever answers.
class _Repo extends Fake implements MediaRepository {
  @override
  void releasePlayback() {}
  @override
  dynamic noSuchMethod(Invocation i) => Completer<Never>().future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Engine engine;
  late _Bloc bloc;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface'
            '.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await getIt.reset();
    engine = _Engine();
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(AuthInterceptor())
      ..registerSingleton<MediaRepository>(_Repo())
      ..registerSingleton<PluginBloc>(_Plugins())
      ..registerSingleton<SettingsRepository>(
          SettingsRepository(prefs, getIt<AuthInterceptor>(), (_, __) async {}))
      ..registerFactory<PlaybackBloc>(() => bloc = _Bloc());
    PlayerEngine.createForTest = () => engine;
  });
  tearDown(() async {
    PlayerEngine.createForTest = null;
    await getIt.reset();
  });

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp.router(
      routerConfig: GoRouter(routes: [
        GoRoute(
            path: '/',
            builder: (_, __) =>
                const PlaybackScreen(pluginId: 'p', mediaId: 'film')),
      ]),
    ));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(engine.opens, hasLength(1));
    // Playing, 40 minutes in.
    engine.at(1);
    await tester.pump();
    engine.at(2400);
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('goes on by itself, from where it was', (tester) async {
    await open(tester);
    bloc.down = true;
    engine.fail('Video player had error: source error');
    await tester.pump(const Duration(seconds: 7)); // grace
    expect(find.text('Riproduzione interrotta'), findsOneWidget);

    // Behind it, no spinner turning: that is for something on its way.
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(PileusSpinner), findsNothing);

    // Still down at the first attempts.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 5));
    expect(engine.opens, hasLength(1));
    expect(find.text('Riproduzione interrotta'), findsOneWidget);

    bloc.down = false;
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(engine.opens, hasLength(2), reason: 'nobody pressed "Riprova"');
    expect(engine.opens.last, const Duration(seconds: 2400));
    expect(find.text('Riproduzione interrotta'), findsNothing);
    await close(tester);
  });

  testWidgets('a reopen that fails too does not lose the position',
      (tester) async {
    await open(tester);
    engine.fail('source error');
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(engine.opens, hasLength(2));
    // It resolves, but the stream itself is still dead.
    engine.onError?.call('source error');
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(engine.opens, hasLength(3));
    expect(engine.opens.last, const Duration(seconds: 2400));
    await close(tester);
  });

  testWidgets('paused by the user, it stays where it is', (tester) async {
    await open(tester);
    await engine.pause();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 3100)));
    engine.fail('source error');
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(minutes: 3));
    await tester.pump();
    expect(engine.opens, hasLength(1));
    expect(find.text('Stream non disponibile'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a decoder that cannot play it is not asked again',
      (tester) async {
    await open(tester);
    engine.fail('MediaCodecVideoRenderer error: decoder failed');
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(minutes: 3));
    expect(engine.opens, hasLength(1));
    await close(tester);
  });
}
