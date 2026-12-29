// The language versions of what's playing, in a resume from Continue
// Watching: the player opens on a stream id and learns the episode later.
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    show
        BrowseResponse,
        DetailsResponse,
        EpisodeInfo,
        ResolveResponse,
        ResolveStreamEvent,
        StreamSource,
        StreamsResponse;
import 'package:pileus/desktop/desktop_playback_screen.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/player/bloc/playback_event.dart';
import 'package:pileus/features/player/bloc/playback_state.dart';
import 'package:pileus/features/player/engine/player_engine.dart';
import 'package:pileus/features/player/playback_episode_cache.dart';
import 'package:pileus/features/player/presentation/playback_screen.dart';
import 'package:pileus/features/player/presentation/widgets/player_overlay.dart';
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

  void at(num sec, {bool playing = true}) {
    this.playing = playing;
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

/// Plays only an episode's own versions ("e1::ita"); [hold] keeps every later
/// one resolving.
class _Bloc extends Bloc<PlaybackEvent, PlaybackState> implements PlaybackBloc {
  static final seen = <SelectStreamEvent>[];
  static bool hold = false;
  static var release = Completer<void>();
  _Bloc() : super(const PlaybackInitial()) {
    on<PlaybackEvent>((e, emit) async {
      if (e is! SelectStreamEvent) return;
      seen.add(e);
      emit(const ResolvingMediaStream());
      if (hold) await release.future;
      emit('::'.allMatches(e.streamId).length == 1
          ? PlaybackReady(
              resolvedUrl: 'http://x/1.m3u8',
              httpHeaders: const {},
              streamId: e.streamId)
          : const PlaybackFailed('stream not resolved'));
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
  /// The stream ids Continue Watching was told, in order.
  static final saved = <String>[];

  /// (stream id, start) of every resolve.
  static final resolved = <(String, double)>[];

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) {
    resolved.add((streamId, startPositionSec));
    return '::'.allMatches(streamId).length == 1
        ? Stream.value(ResolveStreamEvent(
            result: ResolveResponse(resolvedUrl: 'http://x/1.m3u8')))
        : Stream.error(const GrpcError.notFound('stream not resolved'));
  }

  @override
  void releasePlayback() {}

  // As the anime plugin: the version goes after whatever id it is asked with.
  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: [
        StreamSource(id: '$mediaId::ita', label: 'Italiano (Doppiato)'),
        StreamSource(id: '$mediaId::sub', label: 'Giapponese (Sub ITA)'),
      ]);

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    return BrowseResponse(episodes: [
      EpisodeInfo(id: 'e1', title: 'Uno', episodeNumber: 1, seasonNumber: 1),
      EpisodeInfo(id: 'e2', title: 'Due', episodeNumber: 2, seasonNumber: 1),
    ]);
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse();

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #updateProgress) {
      saved.add(i.namedArguments[#mediaId] as String);
    }
    return Completer<Never>().future;
  }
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
    _Bloc.seen.clear();
    _Bloc.hold = false;
    _Repo.saved.clear();
    _Repo.resolved.clear();
    clearPlaybackEpisodeCache();
    final prefs = await SharedPreferences.getInstance();
    await getIt.reset();
    engine = _Engine();
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'p1'))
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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> at(WidgetTester tester, num sec) async {
    engine.at(sec);
    await tester.pump();
    await tester.pump();
  }

  for (final (name, screen)
      in <(String, Widget Function(String stream, Map<String, dynamic> extra))>[
    ('TV', (s, x) => PlaybackScreen(pluginId: 'p', mediaId: s)),
    (
      'phone',
      (s, x) => MobilePlaybackScreen(pluginId: 'p', mediaId: s, extra: x)
    ),
    (
      'computer',
      (s, x) => DesktopPlaybackScreen(pluginId: 'p', mediaId: s, extra: x)
    ),
  ]) {
    group(name, () {
      /// As continueWatchingPlayerExtra sends it: no episode list.
      Future<void> resume(WidgetTester tester, String stream,
          {Map<String, dynamic>? live}) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final extra = live ??
            <String, dynamic>{
              'streamId': stream,
              'pluginId': 'p',
              'parentId': 'serie',
              'title': 'Uno',
              'seekTo': 100,
            };
        await tester.pumpWidget(MaterialApp.router(
          routerConfig:
              GoRouter(initialLocation: '/', initialExtra: extra, routes: [
            GoRoute(path: '/', builder: (_, __) => screen(stream, extra)),
            GoRoute(path: '/home', builder: (_, __) => const Text('HOME')),
          ]),
        ));
        await settle(tester);
      }

      Future<void> openMenu(WidgetTester tester) async {
        if (name == 'TV') {
          tester
              .widget<PlayerOverlay>(find.byType(PlayerOverlay))
              .onOpenSettings();
          await settle(tester);
          await tester.tap(find.text('Lingua'));
        } else {
          if (find.byIcon(Icons.tune_rounded).evaluate().isEmpty) {
            await tester.tapAt(const Offset(300, 200));
            await settle(tester);
          }
          // The double-tap guard is on the clock, and outlives a test.
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 700)));
          await tester.tap(find.byIcon(Icons.tune_rounded));
        }
        await settle(tester);
      }

      Future<void> close(WidgetTester tester) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 10));
      }

      testWidgets('the menu lists the episode\'s own versions', (tester) async {
        await resume(tester, 'e1::sub');
        await at(tester, 101);
        await openMenu(tester);
        await tester.tap(find.text('Italiano (Doppiato)'));
        await settle(tester);
        expect(_Bloc.seen.map((e) => e.streamId), ['e1::sub', 'e1::ita']);
        expect(_Bloc.seen.last.startPositionSec, 101);
        await close(tester);
      });

      testWidgets('the old version is silent while the new one resolves',
          (tester) async {
        await resume(tester, 'e1::sub');
        await at(tester, 101);
        await openMenu(tester);
        _Bloc.hold = true;
        _Bloc.release = Completer<void>(); // in the test's zone
        final opens = engine.opens.length;
        final saves = _Repo.saved.length;
        await tester.tap(find.text('Italiano (Doppiato)'));
        await settle(tester);
        expect(_Bloc.seen.last.streamId, 'e1::ita');
        expect(engine.opens, hasLength(opens), reason: 'still resolving');
        expect(engine.playing, isFalse);
        expect(_Repo.saved.skip(saves), isEmpty,
            reason: 'nor written down as the new version');
        // Its last tick, on its way when it was paused.
        engine.at(101.4, playing: false);
        await tester.pump();
        _Bloc.release.complete();
        await settle(tester);
        expect(engine.opens.last, const Duration(seconds: 101),
            reason: 'from where the old one was');
        await close(tester);
      });

      testWidgets('a stored version that is gone: the episode, same position',
          (tester) async {
        getIt.unregister<PlaybackBloc>();
        getIt.registerFactory<PlaybackBloc>(
            () => PlaybackBloc(getIt<MediaRepository>()));
        await resume(tester, 'e1::sub::ita');
        // A resolve's stream is torn down outside the fake clock: two here.
        for (var i = 0; i < 2; i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)));
          await settle(tester);
        }
        expect(_Repo.resolved, [('e1::sub::ita', 100.0), ('e1::ita', 100.0)]);
        expect(engine.opens.single, const Duration(seconds: 100));
        await at(tester, 101);
        await tester.pump(const Duration(seconds: 16));
        expect(_Repo.saved.toSet(), {'e1::ita'});
        await close(tester);
      });

      // The computer has no source list of its own on a live channel.
      if (name != 'computer') {
        testWidgets('live: the old source is silent too', (tester) async {
          await resume(tester, 'a::1', live: const {
            'isLive': true,
            'title': 'Canale',
            'streamId': 'a::1',
            'liveSources': ['a::1', 'a::2'],
            'liveSourceLabels': ['Prima', 'Seconda'],
          });
          await at(tester, 5);
          _Bloc.hold = true;
          if (name == 'TV') {
            tester
                .widget<PlayerLiveOverlay>(find.byType(PlayerLiveOverlay))
                .onSwitchSource('a::2', 'Seconda');
          } else {
            await openMenu(tester);
            await tester.tap(find.text('Seconda'));
          }
          await settle(tester);
          expect(_Bloc.seen.last.streamId, 'a::2');
          expect(engine.playing, isFalse);
          await close(tester);
        });
      }
    });
  }
}
