// Music and podcasts on Linux and Windows: AudioController on the real
// libmpv, fed by a small server of its own. In real time, without a sound
// card.
@TestOn('linux')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart'
    show JustAudioPlatform;
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_queue.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/desktop_audio_engine.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _seconds = 12;

Uint8List _wav() {
  const rate = 8000, n = rate * _seconds * 2;
  final b = ByteData(44 + n);
  void text(int at, String t) {
    for (var i = 0; i < t.length; i++) {
      b.setUint8(at + i, t.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  b.setUint32(4, 36 + n, Endian.little);
  text(8, 'WAVEfmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  text(36, 'data');
  b.setUint32(40, n, Endian.little);
  return b.buffer.asUint8List();
}

/// "gone…": 404. "cut…": the first time, half of it and the line drops.
class _Server {
  late final HttpServer _http;
  final asked = <String>[];
  bool refuse = false;
  String get base => 'http://127.0.0.1:${_http.port}';

  Future<void> start() async {
    final data = _wav();
    _http = await HttpServer.bind('127.0.0.1', 0);
    _http.listen((r) async {
      final id = r.uri.pathSegments.last;
      final res = r.response;
      final cut = id.startsWith('cut') && !asked.contains(id);
      final after = id.startsWith('cut') && !cut && refuse;
      asked.add(id);
      if (id.startsWith('gone') || after) {
        res.statusCode = 404;
        return res.close();
      }
      final range = RegExp(r'bytes=(\d+)')
          .firstMatch(r.headers.value(HttpHeaders.rangeHeader) ?? '');
      final from = range == null ? 0 : int.parse(range[1]!);
      if (range != null) {
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(
            'content-range', 'bytes $from-${data.length - 1}/${data.length}');
      }
      res.headers
        ..set('accept-ranges', 'bytes')
        ..contentType = ContentType('audio', 'wav')
        ..contentLength = data.length - from;
      if (cut) {
        final s = await res.detachSocket();
        s.add(data.sublist(0, data.length ~/ 2));
        await s.flush();
        s.destroy();
        return;
      }
      try {
        res.add(Uint8List.sublistView(data, from));
        await res.close();
      } catch (_) {}
    });
  }

  Future<void> stop() => _http.close(force: true);
}

class _Auth extends Fake implements AuthBloc {
  @override
  Stream<AuthState> get stream => const Stream.empty();
}

class _Repo extends Fake implements MediaRepository {
  _Repo(this.base);
  final String base;

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
          {bool forceRefresh = false}) async =>
      StreamsResponse(sources: [StreamSource(id: mediaId, label: 'Audio')]);

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) async* {
    yield ResolveStreamEvent(
        result: ResolveResponse(resolvedUrl: '$base/$streamId'));
  }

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
    if (i.memberName == #deleteProgress) {
      return Future<bool>.value(true);
    }
    return super.noSuchMethod(i);
  }
}

AudioTrack song(String id) => AudioTrack(pluginId: 'm', id: id, title: id);
const episode = AudioTrack(
    pluginId: 'pod',
    id: 'e1',
    title: 'e1',
    mediaType: 'podcast',
    showId: 'show');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final c = AudioController.instance;
  final server = _Server();

  setUpAll(() async {
    DesktopAudioEngine.output = 'null';
    DesktopAudioEngine.register();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.ryanheise.audio_session'), (_) async => null);
    // The media session's cover cache asks for a folder.
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => Directory.systemTemp.path);
    await server.start();
  });
  tearDownAll(server.stop);
  setUp(() async {
    c.recover = () async => true;
    c.recoverPause = const Duration(milliseconds: 5);
    server.refuse = false;
    server.asked.clear();
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    getIt
      ..registerSingleton<SharedPreferences>(
          await SharedPreferences.getInstance())
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'anna'))
      ..registerSingleton<AuthBloc>(_Auth())
      ..registerSingleton<MediaRepository>(_Repo(server.base));
  });
  tearDown(() async {
    c.queue.repeat = AudioRepeat.off;
    await c.stop();
  });

  Future<void> until(bool Function() ok, String what,
      {int seconds = 10}) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (!ok()) {
      if (DateTime.now().isAfter(end)) {
        fail('$what: ${c.track?.id} at ${c.position} of ${c.duration}, '
            'playing ${c.playing}, loading ${c.loading}, error ${c.error}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Duration s(num v) => Duration(milliseconds: (v * 1000).round());
  bool going(num from) => c.playing && !c.loading && c.position > s(from);

  test('plays, pauses, moves, goes on to the next, back, to the end', () async {
    await c.play([song('a'), song('b')]);
    await until(() => going(.3), 'starts');
    expect(c.duration, s(_seconds));

    c.pause();
    await until(() => !c.playing, 'pauses');
    await Future<void>.delayed(s(.2));
    final at = c.position;
    await Future<void>.delayed(s(.6));
    expect(c.position, at);

    c.resume();
    c.seek(s(9));
    await until(() => going(9.2), 'moves');
    expect(c.position, lessThan(s(10)));

    // By itself, the next one being ready: nothing is loaded again.
    var loads = 0;
    void count() => loads += c.loading ? 1 : 0;
    c.addListener(count);
    await until(() => c.track!.id == 'b' && going(.2), 'goes on');
    c.removeListener(count);
    expect(loads, 0);
    expect(c.position, lessThan(s(2)));
    expect([for (final t in AudioHistory.recent('m')) t.id], ['b', 'a']);

    c.previousTrack();
    await until(() => c.track!.id == 'a' && going(.2), 'back');
    c.next();
    await until(() => c.track!.id == 'b' && going(.2), 'next');

    c.seek(s(_seconds - .8));
    await until(() => !c.playing, 'ends');
    expect(c.track!.id, 'b');
    expect(c.error, isNull);
    c.resume();
    await until(() => going(.2), 'plays again');
    expect(c.position, lessThan(s(2)));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('repeat: the same song starts again', () async {
    c.queue.repeat = AudioRepeat.one;
    await c.play([song('a'), song('b')]);
    await until(() => going(.2), 'starts');
    c.seek(s(_seconds - .8));
    await until(() => c.position > s(_seconds - 1), 'near the end');
    await until(() => going(.2) && c.position < s(3), 'again');
    expect(c.track!.id, 'a');
  });

  test('a song that is gone: said at once if tapped, skipped in the list',
      () async {
    await c.play([song('gone1')]);
    await until(() => c.error != null, 'says so', seconds: 5);
    expect(c.playing, isFalse);

    await c.play([song('a'), song('gone2'), song('b')]);
    await until(() => going(.2), 'starts');
    c.seek(s(_seconds - .8));
    await until(() => c.track!.id == 'b' && going(.2), 'skips it');
  });

  test('the line drops halfway: the song goes on from there', () async {
    await c.play([song('cut1'), song('b')]);
    await until(() => going(.2), 'starts');
    c.seek(s(5));
    await until(() => going(7), 'past the cut');
    expect(c.track!.id, 'cut1');
    expect(server.asked.where((x) => x == 'cut1').length, greaterThan(1));
  });

  test('the line drops and nothing answers: not a song listened to the end',
      () async {
    server.refuse = true;
    await c.play([song('cut2')]);
    await until(() => going(.2), 'starts');
    c.seek(s(5));
    await until(() => c.error != null, 'says so', seconds: 20);
    expect(c.position, greaterThan(s(4)));
    expect(c.position, lessThan(s(8)));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('podcast: from where it was left, at its speed, finished at the end',
      () async {
    await c.setSpeed(2);
    AudioHistory.savePosition(episode, s(5), s(_seconds));
    await c.play([episode]);
    await until(() => going(5.2), 'goes on from there');
    expect(c.position, lessThan(s(8)));
    final at = c.position;
    await Future<void>.delayed(s(1));
    expect(c.position - at, greaterThan(s(1.6)));

    await until(() => !c.playing, 'ends');
    expect(AudioHistory.positions('pod')['e1']!.done, isTrue);
    await c.setSpeed(1);
  });

  test('podcast: closing the player keeps where it was', () async {
    await c.play([episode]);
    c.seek(s(6));
    await until(() => going(6.2), 'plays');
    final at = c.position;
    await c.stop();
    expect(c.active, isFalse);
    expect(AudioHistory.positions('pod')['e1']!.position,
        greaterThanOrEqualTo(at - s(1)));
  });

  test('the last of several taps wins, and after a stop it plays again',
      () async {
    unawaited(c.play([song('a')]));
    unawaited(c.play([song('gone3')]));
    await c.play([song('b')]);
    await until(() => c.track!.id == 'b' && going(.2), 'the last');
    await c.stop();
    await c.play([song('a')]);
    await until(() => c.track!.id == 'a' && going(.2), 'after a stop');
  });

  test('the volume is kept', () async {
    await c.play([song('a')]);
    await c.setVolume(.4);
    expect(c.volume, .4);
    // Not 40: mpv cubes it (mpv_volume.dart).
    final engine = JustAudioPlatform.instance as DesktopAudioEngine;
    await until(() => (engine.mpvLevel - 63.2).abs() < .1, 'mpv at 63.2');
    await c.setVolume(3);
    expect(c.volume, 1);
  });
}
