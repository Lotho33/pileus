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

/// The native player: holds the sources it's given, and plays to the end
/// only when a test says so ([finish]) (see audio_controller_test.dart's
/// copy — the controller needs a real player).
class _Native extends AudioPlayerPlatform {
  _Native(super.id);
  final events = StreamController<PlaybackEventMessage>.broadcast();
  final urls = <String>[];
  int index = 0;
  Duration at = Duration.zero;
  bool playing = false;
  var state = ProcessingStateMessage.idle;

  static const length = Duration(seconds: 200);

  void emit() => events.add(PlaybackEventMessage(
      processingState: state,
      updateTime: DateTime.now(),
      updatePosition: at,
      bufferedPosition: at,
      duration: length,
      icyMetadata: null,
      currentIndex: index,
      androidAudioSessionId: null));

  /// The track playing ends: on to the next one, if it has it.
  void finish() {
    if (index + 1 < urls.length) {
      index++;
      at = Duration.zero;
    } else {
      at = length;
      state = ProcessingStateMessage.completed;
    }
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
    if (r.endIndex <= index) index -= r.endIndex - r.startIndex;
    emit();
    return ConcatenatingRemoveRangeResponse();
  }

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

class _Auth extends Fake implements AuthBloc {
  final states = StreamController<AuthState>.broadcast();
  @override
  Stream<AuthState> get stream => states.stream;
}

class _Repo extends Fake implements MediaRepository {
  final resolved = <String>[];

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
          {bool forceRefresh = false}) async =>
      StreamsResponse(sources: [StreamSource(id: mediaId, label: 'Audio')]);

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) async* {
    resolved.add(streamId);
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
      const [];

  @override
  void releasePlayback() {}

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #updateProgress) {
      return Future<ProgressResponse?>.value(ProgressResponse());
    }
    if (i.memberName == #deleteProgress) return Future<bool>.value(true);
    return super.noSuchMethod(i);
  }
}

AudioTrack song(String id) => AudioTrack(pluginId: 'yt', id: id, title: id);

Future<void> settle() => Future.delayed(const Duration(milliseconds: 60));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = _Platform();
  final auth = _Auth();
  final c = AudioController.instance;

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
    await getIt.reset();
    getIt
      ..registerSingleton<SharedPreferences>(
          await SharedPreferences.getInstance())
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'anna'))
      ..registerSingleton<AuthBloc>(auth)
      ..registerSingleton<MediaRepository>(_Repo());
  });
  tearDown(() async {
    c.cancelSleep();
    c.queue.repeat = AudioRepeat.off;
    await c.stop();
    await settle();
  });

  test('"stop at the end of the track" does not follow into a new playlist',
      () async {
    await c.play([song('a'), song('b')]);
    await settle();
    c.sleep(null);
    expect(c.sleepAtEnd, isTrue);

    // A new playlist starts before 'a' ends.
    await c.play([song('c'), song('d')]);
    await settle();
    expect(c.sleepAtEnd, isFalse);
    expect(platform.last.urls, ['http://x/c']);

    platform.last.finish(); // 'c' ends, 'd' is next
    await settle();
    expect(c.active, isTrue);
    expect(c.track!.id, 'd');
    expect(c.playing, isTrue);
    expect(platform.last.urls, ['http://x/d']);
  });

  test('a timed sleep still stops the music after changing playlist',
      () async {
    await c.play([song('a')]);
    await settle();
    c.sleep(const Duration(milliseconds: 500));
    expect(c.sleepAt, isNotNull);

    await c.play([song('b')]);
    await settle();
    expect(c.sleepAt, isNotNull);
    expect(c.playing, isTrue);

    // Well past when the timer set on 'a' fires.
    await Future.delayed(const Duration(milliseconds: 700));
    expect(c.playing, isFalse);
    expect(c.sleepAt, isNull);
    expect(c.track!.id, 'b');
  });
}
