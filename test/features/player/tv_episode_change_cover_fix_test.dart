// Changing episode uncovered the stopped video (its first frame, a grey smudge
// on black) with the old episode's "Salta sigla", until the next one was ready.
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
import 'package:pileus/shared/player/player_loading_backdrop.dart';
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
  // As on Android: paused, back at 0:00, that frame still on screen.
  @override
  Future<void> stop() async {
    playing = false;
    position = Duration.zero;
    notifyListeners();
  }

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

const _skips = '[{"skipType":"op","interval":{"startTime":0,"endTime":20}}]';

/// The first episode resolves at once, the next one never does.
class _Bloc extends Bloc<PlaybackEvent, PlaybackState> implements PlaybackBloc {
  bool _first = true;
  _Bloc() : super(const PlaybackInitial()) {
    on<PlaybackEvent>((e, emit) {
      emit(const ResolvingMediaStream());
      if (_first) {
        emit(const PlaybackReady(
            resolvedUrl: 'http://x/1.m3u8',
            httpHeaders: {},
            extra: {'skip_times': _skips},
            streamId: 's1'));
      }
      _first = false;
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
      ..registerFactory<PlaybackBloc>(() => _Bloc());
    PlayerEngine.createForTest = () => engine;
  });
  tearDown(() async {
    PlayerEngine.createForTest = null;
    await getIt.reset();
  });

  testWidgets('the old picture and its «Salta sigla» go at once',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp.router(
      routerConfig: GoRouter(
        initialLocation: '/',
        initialExtra: const {
          'episodeList': ['e1', 'e2'],
          'episodeTitles': ['Uno', 'Due'],
          'episodeIndex': 0,
        },
        routes: [
          GoRoute(
              path: '/',
              builder: (_, __) =>
                  const PlaybackScreen(pluginId: 'p', mediaId: 'e1')),
        ],
      ),
    ));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    double cover() => tester
        .widget<AnimatedOpacity>(find
            .ancestor(
                of: find.byType(PlayerLoadingBackdrop),
                matching: find.byType(AnimatedOpacity))
            .first)
        .opacity;
    engine.at(1);
    await tester.pump();
    expect(cover(), 0);
    expect(find.text('Salta sigla'), findsOneWidget);
    engine.at(600);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Salta sigla'), findsNothing);

    tester.widget<PlayerOverlay>(find.byType(PlayerOverlay)).onNextEpisode!();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Due'), findsWidgets);
    expect(find.text('Salta sigla'), findsNothing);
    expect(cover(), 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
