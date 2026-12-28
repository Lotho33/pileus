import 'dart:async';
import 'dart:io';

import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_downloads.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/downloads/data/downloads_local_index.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The native player: keeps the sources it is given (their URIs) and never
/// fails by itself.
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
        androidAudioSessionId: null,
      ));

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
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async =>
      SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async =>
      SetSpeedResponse();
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

  void moveTo(Duration d) {
    at = d;
    emit();
  }

  /// The track playing ends: on to the next one, if there is one.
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

/// Every call is recorded: a track that is already on the device must not
/// produce any of them.
class _Repo extends Fake implements MediaRepository {
  final streams = <String>[];
  final resolved = <String>[];

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
      {bool forceRefresh = false}) async {
    streams.add(mediaId);
    return StreamsResponse(
        sources: [StreamSource(id: mediaId, label: 'Audio')]);
  }

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) async* {
    resolved.add(streamId);
    yield ResolveStreamEvent(
        result: ResolveResponse(resolvedUrl: 'http://x/$streamId'));
  }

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
  late Directory dir;
  late SharedPreferences prefs;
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
    c.recover = () async => true;
    c.recoverPause = const Duration(milliseconds: 5);
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    prefs = await SharedPreferences.getInstance();
    dir = await Directory.systemTemp.createTemp('pileus_audio_local');
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthBloc>(auth)
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt-a', 'A'))
      ..registerSingleton<MediaRepository>(repo = _Repo());
    AudioDownloads.instance.resetForTest();
  });

  tearDown(() async {
    await c.stop();
    await settle();
    await dir.delete(recursive: true);
    await getIt.reset();
  });

  /// A copy of [t] on this device, as [AudioDownloads] would leave it.
  Future<String> seed(AudioTrack t,
      {int bytes = 4096, bool empty = false}) async {
    final path = '${dir.path}/${t.id}.m4a';
    await File(path).writeAsBytes(empty ? const [] : List.filled(bytes, 7));
    await DownloadsLocalIndex(prefs).markFetched(
      DownloadInfo(
        downloadId: 'dl-${t.id}',
        pluginId: t.pluginId,
        mediaId: t.id,
        title: t.title,
        fileBytes: Int64(bytes),
        container: 'm4a',
      ),
      localPath: path,
      profileId: 'A',
      fileBytes: empty ? 0 : bytes,
    );
    return path;
  }

  test('un brano già sul telefono parte dal file senza chiamare il server',
      () async {
    final t = song('a');
    final path = await seed(t);

    await c.play([t]);
    await settle();

    expect(c.playing, isTrue,
        reason:
            'error=${c.error} loading=${c.loading} urls=${platform.last.urls}');
    expect(c.track!.id, 'a');
    expect(platform.last.urls, [Uri.file(path).toString()]);
    // Not a single RPC: no streams, no address.
    expect(repo.streams, isEmpty);
    expect(repo.resolved, isEmpty);
  });

  test('il file locale che non c\'è più torna alla rete', () async {
    final t = song('b');
    final path = await seed(t);
    await File(path).delete();

    await c.play([t]);
    await settle();

    expect(c.playing, isTrue);
    expect(platform.last.urls, ['http://x/b']);
    expect(repo.streams, ['b']);
  });

  test('un file locale vuoto (copia mai finita) torna alla rete', () async {
    final t = song('c');
    await seed(t, empty: true);

    await c.play([t]);
    await settle();

    expect(platform.last.urls, ['http://x/c']);
    expect(repo.resolved, ['c']);
  });

  test('anche il successivo già sul telefono parte senza rete', () async {
    final a = song('a');
    final b = song('b');
    await seed(a);
    await seed(b);

    await c.play([a, b]);
    await settle();
    platform.last.moveTo(const Duration(seconds: 120));
    await Future.delayed(const Duration(milliseconds: 400));

    expect(repo.streams, isEmpty);
    expect(platform.last.urls.length, 2);
    expect(platform.last.urls[1], Uri.file('${dir.path}/b.m4a').toString());

    platform.last.finish();
    await settle();
    expect(c.track!.id, 'b');
    expect(c.playing, isTrue);
  });

  test('una puntata di podcast dal file riprende come prima', () async {
    const t = AudioTrack(
      pluginId: 'pod',
      id: 'e1',
      title: 'Puntata',
      mediaType: 'podcast',
      showId: 'show',
      duration: _Native.length,
    );
    final path = await seed(t);
    AudioHistory.savePosition(t, const Duration(seconds: 42), _Native.length);

    await c.play([t]);
    await settle();

    expect(platform.last.urls, [Uri.file(path).toString()]);
    expect(platform.last.at, const Duration(seconds: 42));
    expect(c.playing, isTrue);
  });
}
