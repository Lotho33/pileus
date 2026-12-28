import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_event.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The native player: holds the sources it's given (see
/// audio_controller_test.dart's copy — the controller needs a real player to
/// load a podcast episode into).
class _Native extends AudioPlayerPlatform {
  _Native(super.id);
  final events = StreamController<PlaybackEventMessage>.broadcast();
  final urls = <String>[];
  Duration at = Duration.zero;
  var state = ProcessingStateMessage.idle;

  static const length = Duration(seconds: 200);

  void emit() => events.add(PlaybackEventMessage(
      processingState: state,
      updateTime: DateTime.now(),
      updatePosition: at,
      bufferedPosition: at,
      duration: length,
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: null));

  List<String> _urls(List<AudioSourceMessage> l) =>
      [for (final s in l) (s as UriAudioSourceMessage).uri];

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => events.stream;
  @override
  Future<LoadResponse> load(LoadRequest r) async {
    urls
      ..clear()
      ..addAll(_urls(
          (r.audioSourceMessage as ConcatenatingAudioSourceMessage).children));
    at = r.initialPosition ?? Duration.zero;
    state = ProcessingStateMessage.ready;
    emit();
    return LoadResponse(duration: length);
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
      ConcatenatingInsertAllRequest r) async {
    urls.insertAll(r.index, _urls(r.children));
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
      ConcatenatingRemoveRangeRequest r) async {
    urls.removeRange(r.startIndex, r.endIndex);
    emit();
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<PlayResponse> play(PlayRequest r) async => PlayResponse();
  @override
  Future<PauseResponse> pause(PauseRequest r) async => PauseResponse();
  @override
  Future<SeekResponse> seek(SeekRequest r) async {
    at = r.position ?? Duration.zero;
    emit();
    return SeekResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async =>
      SetSpeedResponse();
  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async =>
      SetVolumeResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest r) async =>
      SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
          SetSkipSilenceRequest r) async =>
      SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest r) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
          SetShuffleModeRequest r) async =>
      SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
          SetShuffleOrderRequest r) async =>
      SetShuffleOrderResponse();
  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
          SetAndroidAudioAttributesRequest r) async =>
      SetAndroidAudioAttributesResponse();
}

class _Platform extends JustAudioPlatform {
  late _Native last;
  @override
  Future<AudioPlayerPlatform> init(InitRequest r) async => last = _Native(r.id);
  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest r) async =>
      DisposePlayerResponse();
  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
          DisposeAllPlayersRequest r) async =>
      DisposeAllPlayersResponse();
}

/// Records every progress write together with the profile the interceptor
/// points at *right then* — that's the id the real interceptor stamps on
/// `x-profile-id`, and AudioHistory keys the local row by the same value.
class _RecordingMediaRepository extends MediaRepository {
  _RecordingMediaRepository(super.prefs, super.interceptor);

  final writes = <({String id, int seconds, String profile})>[];

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: [StreamSource(id: mediaId, label: 'Audio')]);

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
          {double startPositionSec = 0, bool takeOver = false}) =>
      Stream.value(
          ResolveStreamEvent(result: ResolveResponse(resolvedUrl: 'http://x')));

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];

  @override
  void releasePlayback() {}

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
    writes.add((
      id: mediaId,
      seconds: position.inSeconds,
      profile: getIt<AuthInterceptor>().profileId ?? '',
    ));
    return ProgressResponse();
  }
}

/// Scripted [AuthRepository]: the stored session and the local profile list
/// `_onSelectProfile` reads, nothing else.
class _ScriptedAuthRepository extends AuthRepository {
  _ScriptedAuthRepository(
    this.session,
    this.profiles,
    SharedPreferences prefs,
    AuthInterceptor interceptor,
  ) : super(
            prefs,
            AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
            interceptor);

  final DeviceSession? session;
  final List<LocalProfile> profiles;

  @override
  Future<DeviceSession?> getStoredSession() async => session;

  @override
  Future<List<LocalProfile>> getLocalProfiles() async => profiles;
}

LocalProfile _profile(String id) => LocalProfile()
  ..profileId = id
  ..profileName = 'Profile $id';

AudioTrack episode(String id) => AudioTrack(
    pluginId: 'pod',
    id: id,
    title: id,
    mediaType: 'podcast',
    showId: 'show',
    duration: _Native.length);

Future<void> settle() => Future.delayed(const Duration(milliseconds: 60));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = _Platform();
  final c = AudioController.instance;
  late SharedPreferences prefs;
  late AuthInterceptor interceptor;
  late _RecordingMediaRepository repo;

  setUpAll(() {
    JustAudioPlatform.instance = platform;
    // The media session's cover cache asks for a folder.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => Directory.systemTemp.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('com.ryanheise.audio_session'), (_) async {
      return null;
    });
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    interceptor = AuthInterceptor()..setCredentials('jwt', 'anna');
    repo = _RecordingMediaRepository(prefs, interceptor);
    await getIt.reset();
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(interceptor)
      ..registerSingleton<MediaRepository>(repo);
    // _onSelectProfile resets these two lazy singletons.
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo),
        dispose: (b) => b.close());
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo),
        dispose: (b) => b.close());
  });

  tearDown(() async {
    await c.stop();
    await getIt.reset();
    await settle();
  });

  test(
      'switching profile while a podcast plays keeps the resume point with '
      'the profile that listened it, on the server and locally', () async {
    final session = DeviceSession()
      ..isAuthorized = true
      ..deviceJwt = 'jwt';
    final auth = AuthBloc(_ScriptedAuthRepository(
        session, [_profile('anna'), _profile('bafo')], prefs, interceptor));
    addTearDown(auth.close);
    // Registered before the first play: that's when AudioController starts
    // listening to it (the same way main.dart's wiring does).
    getIt.registerSingleton<AuthBloc>(auth);

    await c.play([episode('e1')], from: const Duration(seconds: 100));
    await settle();
    expect(c.playing, isTrue);
    expect(c.position.inSeconds, 100);
    expect(repo.writes, isEmpty);

    auth.add(const SelectProfileEvent('bafo'));
    await auth.stream.firstWhere(
        (s) => s is AuthenticatedState && s.activeProfileId == 'bafo');
    await settle();

    // The switch still closes playback…
    expect(c.active, isFalse);
    // …but the point Anna reached goes to Anna, not to Bafo.
    expect(repo.writes, [(id: 'e1', seconds: 100, profile: 'anna')]);
    // The local row is keyed by the interceptor's id at write time, so it is
    // read straight from SharedPreferences: [position, duration] in seconds,
    // and since the resume point is picked by recency, when it was written.
    final saved =
        jsonDecode(prefs.getString('audio_positions:anna:pod')!)['e1'];
    expect(saved.take(2), [100, 200]);
    expect(saved[2], isA<int>());
    // What Bafo finds now: nothing of Anna's.
    expect(AudioHistory.positions('bafo'), isEmpty);
    expect(prefs.getKeys().where((k) => k.startsWith('audio_positions:bafo')),
        isEmpty);
    expect(interceptor.profileId, 'bafo');
  });
}
