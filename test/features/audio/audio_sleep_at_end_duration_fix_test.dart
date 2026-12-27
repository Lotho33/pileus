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

/// How long the native player reports for each track.
const lengths = <String, Duration>{
  'a': Duration(seconds: 200),
  'b': Duration(seconds: 600),
};

/// The native player: holds the sources it's given, and plays to the end
/// only when a test says so ([complete]) (see audio_controller_test.dart's
/// copy — the controller needs a real player).
class _Native extends AudioPlayerPlatform {
  _Native(super.id);
  final events = StreamController<PlaybackEventMessage>.broadcast();
  final urls = <String>[];
  int index = 0;
  Duration at = Duration.zero;
  Duration length = Duration.zero;
  bool playing = false;
  var state = ProcessingStateMessage.idle;

  void emit() => events.add(PlaybackEventMessage(
      processingState: state,
      updateTime: DateTime.now(),
      updatePosition: at,
      bufferedPosition: at,
      duration: length,
      icyMetadata: null,
      currentIndex: index,
      androidAudioSessionId: null));

  /// The track that's on comes to its end.
  void complete() {
    at = length;
    state = ProcessingStateMessage.completed;
    emit();
  }

  List<String> _urls(List<AudioSourceMessage> l) =>
      [for (final s in l) (s as UriAudioSourceMessage).uri];

  String _idOf(String url) => Uri.parse(url).pathSegments.last;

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
    length = lengths[_idOf(urls.first)] ?? Duration.zero;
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
  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
          {bool forceRefresh = false}) async =>
      StreamsResponse(sources: [StreamSource(id: mediaId, label: 'Audio')]);

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) async* {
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

AudioTrack song(String id, Duration d) =>
    AudioTrack(pluginId: 'yt', id: id, title: id, duration: d);

Future<void> settle() => Future.delayed(const Duration(milliseconds: 120));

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

  test('"stop at the end of the track" shows the next track\'s length',
      () async {
    await c.play([song('a', lengths['a']!), song('b', lengths['b']!)]);
    await settle();
    expect(c.track!.id, 'a');
    expect(c.duration, lengths['a']);

    c.sleep(null);
    platform.last.complete(); // 'a' is over, 'b' is next
    await settle();

    // Parked on 'b', paused, and the player still holds 'a'.
    expect(c.track!.id, 'b');
    expect(c.track!.duration, lengths['b']);
    expect(c.playing, isFalse);
    expect(platform.last.urls, ['http://x/a']);

    // What's on screen is 'b': its length, not the finished one's.
    expect(c.duration, lengths['b']);

    // A seek the user makes lands on 'b', past where 'a' ended.
    c.seek(const Duration(seconds: 400));
    expect(c.position, const Duration(seconds: 400));

    // Playing on starts 'b' where the seek left it.
    c.resume();
    await settle();
    await settle();
    expect(platform.last.urls, ['http://x/b']);
    expect(platform.last.at, const Duration(seconds: 400));
    expect(c.duration, lengths['b']);
  });

  test('without the sleep the next track is loaded for real', () async {
    await c.play([song('a', lengths['a']!), song('b', lengths['b']!)]);
    await settle();
    platform.last.complete();
    await settle();
    await settle();

    expect(c.track!.id, 'b');
    expect(c.playing, isTrue);
    expect(platform.last.urls, ['http://x/b']);
    expect(c.duration, lengths['b']);

    c.seek(const Duration(seconds: 100));
    await settle();
    expect(platform.last.at, const Duration(seconds: 100));
  });
}
