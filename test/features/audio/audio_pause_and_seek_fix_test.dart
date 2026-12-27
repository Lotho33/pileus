import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_queue.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _length = Duration(seconds: 200);

class _Native extends AudioPlayerPlatform {
  _Native(super.id);
  final events = StreamController<PlaybackEventMessage>.broadcast();
  final urls = <String>[];
  int index = 0;
  Duration at = Duration.zero;
  bool playing = false;
  var state = ProcessingStateMessage.idle;

  void reset() {
    urls.clear();
    index = 0;
    at = Duration.zero;
    playing = false;
    state = ProcessingStateMessage.idle;
  }

  void emit({int? error}) => events.add(PlaybackEventMessage(
      processingState: state,
      updateTime: DateTime.now(),
      updatePosition: at,
      bufferedPosition: at,
      duration: _length,
      icyMetadata: null,
      currentIndex: index,
      androidAudioSessionId: null,
      errorCode: error,
      errorMessage: error == null ? null : 'boom'));

  void moveTo(Duration d) {
    at = d;
    emit();
  }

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
    index = r.initialIndex ?? 0;
    at = r.initialPosition ?? Duration.zero;
    state = ProcessingStateMessage.ready;
    emit();
    return LoadResponse(duration: _length);
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
          ConcatenatingInsertAllRequest r) async =>
      ConcatenatingInsertAllResponse();

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
          ConcatenatingRemoveRangeRequest r) async =>
      ConcatenatingRemoveRangeResponse();

  @override
  Future<PlayResponse> play(PlayRequest r) async {
    playing = true;
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest r) async {
    playing = false;
    return PauseResponse();
  }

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
  _Native? last;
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

class _Auth extends Fake implements AuthBloc {
  final states = StreamController<AuthState>.broadcast();
  @override
  Stream<AuthState> get stream => states.stream;
}

class _Repo extends Fake implements MediaRepository {
  final failing = <String, Object>{};
  List<ContinueWatchingItem> rows = const [];

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
          {bool forceRefresh = false}) async =>
      StreamsResponse(sources: [StreamSource(id: mediaId, label: 'Audio')]);

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) async* {
    if (failing[streamId] case final e?) throw e;
    yield ResolveStreamEvent(
        result: ResolveResponse(resolvedUrl: 'http://x/$streamId'));
  }

  @override
  Future<BrowseResponse> browse(String p, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse(items: const []);

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      rows;

  @override
  void releasePlayback() {}

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #updateProgress) {
      return Future<ProgressResponse?>.value(ProgressResponse());
    }
    if (i.memberName == #deleteProgress) {
      return Future<bool>.value(true);
    }
    return super.noSuchMethod(i);
  }
}

AudioTrack song(String id) => AudioTrack(pluginId: 'yt', id: id, title: id);

AudioTrack episode(String id) => AudioTrack(
    pluginId: 'pod',
    id: id,
    title: id,
    mediaType: 'podcast',
    showId: 'show',
    duration: _length);

Future<void> settle() => Future.delayed(const Duration(milliseconds: 60));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = _Platform();
  final auth = _Auth();
  final c = AudioController.instance;
  late _Repo repo;

  setUpAll(() {
    JustAudioPlatform.instance = platform;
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
    // The player is a singleton: what the last test left is not this one's.
    platform.last?.reset();
    c.recover = () async => true;
    c.recoverPause = const Duration(milliseconds: 5);
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    getIt
      ..registerSingleton<SharedPreferences>(
          await SharedPreferences.getInstance())
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'anna'))
      ..registerSingleton<AuthBloc>(auth)
      ..registerSingleton<MediaRepository>(repo = _Repo());
  });
  tearDown(() async {
    c.queue.repeat = AudioRepeat.off;
    await c.stop();
    await settle();
  });

  test('il brano rotto si passa, ma chi aveva messo in pausa resta in pausa',
      () async {
    await c.play([song('a'), song('b')]);
    await settle();
    platform.last!.moveTo(const Duration(seconds: 90));
    await settle();
    // L'indirizzo non c'e' piu': si riprova una volta, sullo stesso punto.
    platform.last!.emit(error: 2004);
    await settle();
    expect(c.track!.id, 'a');
    c.pause();
    platform.last!.emit(error: 2004);
    await settle();
    expect(c.track!.id, 'b', reason: 'il brano rotto e\' passato');
    expect(c.playing, isFalse, reason: 'l\'utente aveva messo in pausa');
  });

  test('il brano rotto si passa e la coda continua a suonare', () async {
    await c.play([song('a'), song('b')]);
    await settle();
    platform.last!.moveTo(const Duration(seconds: 90));
    await settle();
    platform.last!.emit(error: 2004);
    await settle();
    await settle();
    expect(c.track!.id, 'a');
    platform.last!.emit(error: 2004);
    await settle();
    expect(c.track!.id, 'b', reason: 'il secondo errore passa al brano dopo');
    expect(c.playing, isTrue);
  });

  test('un podcast che riparte da capo durante il caricamento vale',
      () async {
    // Il server dice 40 secondi: chi ha toccato "da capo" intende zero.
    repo.rows = const [
      ContinueWatchingItem(
          providerID: 'pod',
          playableID: 'e1',
          parentID: 'show',
          title: 'e1',
          poster: '',
          progressTime: 40,
          totalTime: 200)
    ];
    unawaited(c.play([episode('e1')]));
    c.seek(Duration.zero);
    await settle();
    expect(platform.last!.at, Duration.zero,
        reason: 'chi riparte da capo mentre carica lo dice');
  });
}