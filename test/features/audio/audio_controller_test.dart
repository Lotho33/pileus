import 'dart:async';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:audio_service_platform_interface/audio_service_platform_interface.dart'
    hide
        PlayRequest,
        PauseRequest,
        SeekRequest,
        SetSpeedRequest,
        SetShuffleModeRequest;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_queue.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The native player: holds the sources it's given, and plays to the end
/// only when a test says so ([finish]).
class _Native extends AudioPlayerPlatform {
  _Native(super.id);
  final events = StreamController<PlaybackEventMessage>.broadcast();
  final urls = <String>[];
  int index = 0;
  Duration at = Duration.zero;
  bool playing = false;
  double speed = 1;
  var state = ProcessingStateMessage.idle;

  static const length = Duration(seconds: 200);

  void emit({int? error}) => events.add(PlaybackEventMessage(
      processingState: state,
      updateTime: DateTime.now(),
      updatePosition: at,
      bufferedPosition: at,
      duration: length,
      icyMetadata: null,
      currentIndex: index,
      androidAudioSessionId: null,
      errorCode: error,
      errorMessage: error == null ? null : 'boom'));

  void moveTo(Duration d) {
    at = d;
    emit();
  }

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
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async {
    speed = r.speed;
    return SetSpeedResponse();
  }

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

/// The system's side: what the notification is told, and its buttons.
class _System extends AudioServicePlatform {
  late AudioHandlerCallbacks buttons;
  late PlaybackStateMessage state;
  @override
  Future<void> configure(ConfigureRequest r) async {}
  @override
  Future<void> setState(SetStateRequest r) async => state = r.state;
  @override
  Future<void> setQueue(SetQueueRequest r) async {}
  @override
  Future<void> setMediaItem(SetMediaItemRequest r) async {}
  @override
  Future<void> stopService(StopServiceRequest r) async {}
  @override
  void setHandlerCallbacks(AudioHandlerCallbacks callbacks) =>
      buttons = callbacks;
}

class _Auth extends Fake implements AuthBloc {
  final states = StreamController<AuthState>.broadcast();
  @override
  Stream<AuthState> get stream => states.stream;
}

class _Repo extends Fake implements MediaRepository {
  final resolved = <String>[];
  final failing = <String, Object>{};
  bool takenOver = false;
  int released = 0;
  final progress = <String, int>{};
  final deleted = <String>[];
  List<ContinueWatchingItem> rows = const [];

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
          {bool forceRefresh = false}) async =>
      StreamsResponse(sources: [StreamSource(id: mediaId, label: 'Audio')]);

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) async* {
    if (takeOver) {
      takenOver = true;
      failing.clear();
    }
    if (failing[streamId] case final e?) throw e;
    resolved.add(streamId);
    yield ResolveStreamEvent(
        result: ResolveResponse(resolvedUrl: 'http://x/$streamId'));
  }

  @override
  Future<BrowseResponse> browse(String p, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse(items: [
        for (final id in ['a', 'r1', 'r2'])
          CatalogItem(
              id: id,
              title: id,
              mediaType: 'music',
              extra: {'album': 'Album $id', 'album_id': 'MPREb$id'}.entries)
      ]);

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      rows;

  @override
  void releasePlayback() => released++;

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #updateProgress) {
      progress[i.namedArguments[#mediaId] as String] =
          (i.namedArguments[#position] as Duration).inSeconds;
      return Future<ProgressResponse?>.value(ProgressResponse());
    }
    if (i.memberName == #deleteProgress) {
      deleted.add(i.namedArguments[#playableID] as String);
      return Future<bool>.value(true);
    }
    return super.noSuchMethod(i);
  }
}

AudioTrack song(String id, {String radio = ''}) =>
    AudioTrack(pluginId: 'yt', id: id, title: id, radioId: radio);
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
  final system = _System();
  final auth = _Auth();
  final c = AudioController.instance;
  late _Repo repo;

  setUpAll(() {
    JustAudioPlatform.instance = platform;
    AudioServicePlatform.instance = system;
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

  test('plays, prepares the next one, goes on without loading again', () async {
    await c.play([song('a'), song('b'), song('c')]);
    await settle();
    expect(c.playing, isTrue);
    expect(platform.last.urls, ['http://x/a']);
    expect(repo.resolved, ['a']);

    platform.last.moveTo(const Duration(seconds: 20));
    await Future.delayed(const Duration(milliseconds: 400));
    expect(repo.resolved, ['a', 'b']);
    expect(platform.last.urls, ['http://x/a', 'http://x/b']);

    platform.last.finish();
    await settle();
    expect(c.track!.id, 'b');
    expect(c.loading, isFalse);
    expect(c.playing, isTrue);
    expect(platform.last.urls, ['http://x/b']);
    expect(repo.resolved, ['a', 'b']);
    expect([for (final t in AudioHistory.recent('yt')) t.id], ['b', 'a']);
  });

  test('a queue changed after preparing plays the new next', () async {
    await c.play([song('a'), song('b')]);
    platform.last.moveTo(const Duration(seconds: 20));
    await Future.delayed(const Duration(milliseconds: 400));
    expect(platform.last.urls.length, 2);
    c.playNext(song('x'));
    await settle();
    platform.last.finish();
    await settle();
    expect(c.track!.id, 'x');
    expect(platform.last.urls.first, 'http://x/x');
  });

  test('the end of the list stops there', () async {
    await c.play([song('a')]);
    await settle();
    platform.last.finish();
    await settle();
    expect(c.playing, isFalse);
    expect(c.track!.id, 'a');
  });

  test('a song alone goes on with its radio', () async {
    await c.play([song('a', radio: 'RD')]);
    await settle();
    expect([for (final e in c.queue.entries) e.track.id], ['a', 'r1', 'r2']);
  });

  group('a song alone, without a radio', () {
    List<String> queued() => [for (final e in c.queue.entries) e.track.id];
    setUp(() {
      for (final id in ['old', 'b', 'a', 'new']) {
        AudioHistory.addRecent(song(id));
      }
      AudioHistory.addRecent(
          const AudioTrack(pluginId: 'other', id: 'z', title: 'z'));
    });

    test('goes on with the other songs played last', () async {
      await c.play([song('a')]);
      await settle();
      expect(queued(), ['a', 'new', 'b', 'old']);
      expect(c.canSkipNext, isTrue);
      await system.buttons.skipToNext(const SkipToNextRequest());
      await settle();
      expect(c.track!.id, 'new');
      platform.last.finish();
      await settle();
      expect(c.track!.id, 'b');
      expect(c.playing, isTrue);
    });

    test('what was queued by hand comes first, and once', () async {
      await c.play([song('x'), song('y')]);
      c.playNext(song('b'));
      await c.play([song('a')]);
      await settle();
      expect(queued().take(2), ['a', 'b']);
      expect(queued().where((id) => id == 'b').length, 1);
      expect(queued(), containsAll(['new', 'old']));
    });

    test('with a radio, in a list, or an episode: as before', () async {
      await c.play([song('a', radio: 'RD')]);
      await settle();
      expect(queued(), ['a', 'r1', 'r2']);
      await c.play([song('a')],
          source: CatalogItem(id: 'single', title: 'Single', isDir: true));
      await settle();
      expect(queued(), ['a']);
      await c.play([song('a'), song('x')]);
      await settle();
      expect(queued(), ['a', 'x']);
      await c.play([episode('e1')]);
      await settle();
      expect(queued(), ['e1']);
    });

    test('"repeat all" goes on repeating it', () async {
      c.queue.repeat = AudioRepeat.all;
      await c.play([song('a')]);
      await settle();
      expect(queued(), ['a']);
    });
  });

  test('the middle button of the notification pauses and plays again',
      () async {
    for (final t in [song('a'), episode('e1')]) {
      await c.play([t]);
      await settle();
      MediaControlMessage middle() => system.state.controls[1];
      // "play" alone is a key Android 16 doesn't deliver.
      expect(middle().action, MediaActionMessage.playPause);
      expect(middle().androidIcon, 'drawable/audio_service_pause');
      expect(
          system.state.systemActions,
          containsAll([
            MediaActionMessage.seek,
            MediaActionMessage.play,
            MediaActionMessage.pause,
          ]));

      await system.buttons
          .click(const ClickRequest(button: MediaButtonMessage.media));
      await settle();
      expect(c.playing, isFalse);
      expect(middle().action, MediaActionMessage.playPause);
      expect(middle().androidIcon, 'drawable/audio_service_play_arrow');

      await system.buttons
          .click(const ClickRequest(button: MediaButtonMessage.media));
      await settle();
      expect(c.playing, isTrue);
    }
  });

  test('a song without its album gets it from its radio', () async {
    c.albumAfter = Duration.zero;
    addTearDown(() => c.albumAfter = const Duration(seconds: 1));
    await c.play([song('a', radio: 'RD'), song('b')]);
    await settle();
    expect(c.track!.album, 'Album a');
    expect(c.track!.albumId, 'MPREba');
    expect(c.playing, isTrue);
    // The same song all along: nothing was loaded again.
    expect(repo.resolved, ['a']);
    expect(AudioHistory.recent('yt').first.album, 'Album a');
  });

  test('the radio of the song playing leaves it playing', () async {
    await c.play([song('a', radio: 'RD'), song('b')]);
    await settle();
    platform.last.moveTo(const Duration(seconds: 50));
    await settle();
    final before = List.of(repo.resolved);
    final loaded = platform.last.urls.first;
    expect(await c.radioFromCurrent('Radio di a'), isTrue);
    await settle();
    expect([for (final e in c.queue.entries) e.track.id], ['a', 'r1', 'r2']);
    expect(c.context, 'Radio di a');
    expect(c.playing, isTrue);
    expect(c.position.inSeconds, greaterThanOrEqualTo(50));
    expect(platform.last.urls.first, loaded);
    expect(repo.resolved.where((id) => id == 'a').length,
        before.where((id) => id == 'a').length);
    platform.last.finish();
    await settle();
    expect(c.track!.id, 'r1');
  });

  test('the end of a list goes on with similar songs, unless switched off',
      () async {
    List<String> ids() => [for (final e in c.queue.entries) e.track.id];
    final list = [song('a', radio: 'RD'), song('b', radio: 'RD')];
    await c.play(list, context: 'Album');
    await settle();
    expect(c.context, 'Album');
    expect(ids(), ['a', 'b']);
    c.next();
    await settle();
    expect(ids(), ['a', 'b', 'r1', 'r2']);

    c.setAutoplay(false);
    await c.play(list);
    c.next();
    await settle();
    expect(ids(), ['a', 'b']);
    c.setAutoplay(true);
    await settle();
    expect(ids(), ['a', 'b', 'r1', 'r2']);
  });

  test('an unavailable song in the list is skipped, a tapped one is told',
      () async {
    repo.failing['b'] = const GrpcError.notFound('non c\'è');
    await c.play([song('a'), song('b'), song('c')]);
    await settle();
    platform.last.finish();
    await settle();
    expect(c.track!.id, 'c');
    expect(c.error, isNull);

    await c.play([song('b'), song('c')]);
    await settle();
    expect(c.track!.id, 'b');
    expect(c.error, isNotNull);
    expect(c.playing, isFalse);
  });

  test('in use on another device: says so, then takes over', () async {
    repo.failing['a'] = const GrpcError.aborted('in riproduzione su «TV»');
    await c.play([song('a')]);
    expect(c.elsewhere, isTrue);
    expect(c.error, contains('TV'));
    await c.retry(takeOver: true);
    await settle();
    expect(repo.takenOver, isTrue);
    expect(c.elsewhere, isFalse);
    expect(c.playing, isTrue);
  });

  test('an expired address is asked again, from the same point', () async {
    await c.play([song('a')]);
    await settle();
    platform.last.moveTo(const Duration(seconds: 90));
    await settle();
    platform.last.emit(error: 2004);
    await settle();
    expect(repo.resolved, ['a', 'a']);
    expect(c.error, isNull);
    expect(platform.last.at.inSeconds, inInclusiveRange(89, 91));
  });

  test('leaving home: finds the server and goes on from the same point',
      () async {
    await c.play([song('a'), song('b')]);
    await settle();
    platform.last.moveTo(const Duration(seconds: 90));
    await settle();
    repo.failing['a'] = const GrpcError.unavailable('no route');
    var tries = 0;
    c.recover = () async {
      if (++tries == 3) repo.failing.clear();
      return false;
    };
    platform.last.emit(error: 2001);
    await settle();
    await settle();
    expect(tries, greaterThanOrEqualTo(3));
    expect(c.track!.id, 'a', reason: 'not skipped');
    expect(c.error, isNull);
    expect(c.playing, isTrue);
    expect(platform.last.at.inSeconds, inInclusiveRange(89, 91));
  });

  test('no network: the wait ends with pause, or another song', () async {
    await c.play([song('a')]);
    await settle();
    repo.failing['a'] = const GrpcError.unavailable('no route');
    platform.last.emit(error: 2001);
    await settle();
    expect(c.playing, isTrue, reason: 'still trying');
    c.pause();
    expect(c.playing, isFalse);
    repo.failing.clear();
    await settle();
    expect(c.playing, isFalse, reason: 'ready, but not started by itself');
    repo.failing['a'] = const GrpcError.unavailable('no route');
    platform.last.emit(error: 2001);
    await c.play([song('b')]);
    await settle();
    expect(c.track!.id, 'b');
    expect(platform.last.urls, ['http://x/b']);
  });

  test('the last tap wins', () async {
    unawaited(c.play([song('a')]));
    await c.play([song('b')]);
    await settle();
    expect(c.track!.id, 'b');
    expect(platform.last.urls, ['http://x/b']);
  });

  test('podcast: resumes where the server says, saves, closes at the end',
      () async {
    repo.rows = const [
      ContinueWatchingItem(
          providerID: 'pod',
          playableID: 'e1',
          parentID: 'show',
          title: 'e1',
          poster: '',
          progressTime: 70,
          totalTime: 200)
    ];
    await c.setSpeed(1.5);
    await c.play([episode('e1')]);
    await settle();
    expect(platform.last.at.inSeconds, 70);
    expect(platform.last.speed, 1.5);
    c.pause();
    expect(repo.progress['e1'], inInclusiveRange(69, 71));
    c.resume();
    platform.last.finish();
    await settle();
    expect(repo.deleted, ['e1']);
    expect(AudioHistory.positions('pod')['e1']!.done, isTrue);

    await c.play([song('a')]);
    await settle();
    expect(platform.last.speed, 1);
  });

  test('sleep at the end of the track: the next one waits', () async {
    await c.play([song('a'), song('b')]);
    await settle();
    c.sleep(null);
    platform.last.finish();
    await settle();
    expect(c.playing, isFalse);
    expect(c.track!.id, 'b');
    c.resume();
    await settle();
    expect(c.playing, isTrue);
    expect(platform.last.urls, ['http://x/b']);
  });

  test('another profile: playback closes', () async {
    await c.play([song('a')]);
    await settle();
    auth.states.add(const ServerDiscoveryRequired());
    await settle();
    expect(c.active, isFalse);
    expect(repo.released, 1);
  });
}
