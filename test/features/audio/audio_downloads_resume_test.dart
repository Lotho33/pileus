import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_downloads.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/downloads/data/downloads_local_index.dart';
import 'package:pileus/features/downloads/device/device_downloads.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

final body = Uint8List.fromList(List.generate(40000, (i) => i % 251));
late HttpServer server;
int port = 0;

/// The server side of a download, as in `audio_downloads_test.dart`: the
/// bytes come from a loopback server, never from the internet.
class _Repo extends Fake implements MediaRepository {
  final calls = <String>[];
  final created = <CreateDownloadRequest>[];
  final downloads = <DownloadInfo>[];
  String status = 'running';

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
      {bool forceRefresh = false}) async {
    calls.add('streams:$mediaId');
    return StreamsResponse(
        sources: [StreamSource(id: 'st-$mediaId', label: 'Audio')]);
  }

  @override
  Future<DownloadOptionsResponse> getDownloadOptions(
      String pluginId, String streamId) async {
    calls.add('options:$streamId');
    return DownloadOptionsResponse(
        available: true,
        variants: [DownloadVariant(id: 'v1', label: 'audio')]);
  }

  @override
  Future<DownloadInfo> createDownload(CreateDownloadRequest r) async {
    calls.add('create:${r.mediaId}');
    created.add(r);
    final info = DownloadInfo(
      downloadId: 'dl-${r.mediaId}',
      pluginId: r.pluginId,
      mediaId: r.mediaId,
      title: r.title,
      status: status,
      fileUrl: 'http://127.0.0.1:$port/audio/${r.mediaId}.m4a',
      fileBytes: Int64(body.length),
      container: 'm4a',
    );
    downloads.add(info);
    return info;
  }

  @override
  Future<ListDownloadsResponse> listDownloads() async {
    calls.add('list');
    return ListDownloadsResponse(downloads: downloads);
  }

  @override
  Future<bool> cancelDownload(String downloadId) async => true;
}

AudioTrack song(String id) => AudioTrack(
    pluginId: 'yt', id: id, title: 'Titolo $id', album: 'Disco');

/// What one profile asked for and has not got yet, saved for the next start.
const key = 'audio.downloads.pending:A';

Future<void> _waitUntil(bool Function() done, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('timeout attendendo: $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// The saved list is written without being awaited: let it land.
Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  final ad = AudioDownloads.instance;
  late Directory dir;
  late SharedPreferences prefs;
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt-a', 'A'))
      ..registerSingleton<MediaRepository>(repo = _Repo());

    dir = Directory.systemTemp.createTempSync('pileus_audio_resume');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async =>
          call.method == 'getApplicationSupportDirectory' ? dir.path : null,
    );

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    server.listen((req) async {
      req.response
        ..statusCode = HttpStatus.ok
        ..contentLength = body.length
        ..add(body);
      await req.response.close();
    });

    ad
      ..resetForTest()
      ..pollInterval = const Duration(milliseconds: 10)
      ..maxPollFailures = 4;
  });

  tearDown(() async {
    ad.resetForTest();
    await server.close(force: true);
    for (final d in repo.downloads) {
      await DeviceDownloads.instance.cancel(d.downloadId);
    }
    dir.deleteSync(recursive: true);
    await getIt.reset();
  });

  test('ciò che il server stava preparando riprende alla riapertura',
      () async {
    final t = song('r1');
    unawaited(ad.download(t));
    await _waitUntil(
        () => ad.state(t).phase == AudioDownloadPhase.onServer, 'sul server');
    await settle();

    // The list of this profile: the server's id (polled as it is, instead of
    // asked for again) and the track, to list, play and remove it.
    final saved = jsonDecode(prefs.getString(key)!);
    expect(saved, hasLength(1));
    expect(saved.single['download'], 'dl-r1');
    expect(saved.single['plugin'], 'yt');
    expect(AudioTrack.fromJson('yt', saved.single['track'])!.id, 'r1');

    // The app is closed while the server still works on it.
    ad.resetForTest();
    expect(ad.state(t).phase, AudioDownloadPhase.absent);
    expect(ad.watching, isFalse);

    // Reopened: the copy picks up by itself, on the download already asked
    // for — no second CreateDownload, no new streams lookup.
    final resumed = ad.resumePending();
    await _waitUntil(() => ad.state(t).isInProgress, 'ripreso');
    expect(repo.calls.where((c) => c == 'create:r1'), hasLength(1));
    expect(repo.calls.where((c) => c == 'streams:r1'), hasLength(1));
    expect(ad.watching, isTrue);

    // The server finishes its job while the app is open again.
    repo.downloads.single.status = 'completed';
    await resumed;
    await settle();

    expect(ad.state(t).phase, AudioDownloadPhase.downloaded);
    expect(File(ad.localPath(t)!).existsSync(), isTrue);
    // Copied: nothing is left to pick up at the next start, and no timer.
    expect(prefs.getString(key), isNull);
    expect(ad.watching, isFalse);
  });

  test('un errore non fa perdere la lista: si ritenta alla riapertura',
      () async {
    final t = song('r2');
    repo.status = 'canceled';
    await expectLater(ad.download(t), throwsA(isA<AudioDownloadException>()));
    await settle();

    // The reason stays for whoever looks at the track, and the list stays too.
    expect(ad.state(t).error, 'Download non riuscito');
    expect(jsonDecode(prefs.getString(key)!), hasLength(1));

    ad.resetForTest();
    final resumed = ad.resumePending();
    await _waitUntil(() => ad.state(t).isInProgress, 'ripreso in corso');
    expect(repo.calls.where((c) => c == 'create:r2'), hasLength(1));

    // It goes again, and this time it lands.
    repo.downloads.single.status = 'completed';
    await resumed;
    await settle();
    expect(ad.state(t).phase, AudioDownloadPhase.downloaded);
    expect(prefs.getString(key), isNull);
  });

  test('la lista è quella del profilo: per un altro è vuota, nessun timer',
      () async {
    // Written by an earlier run, under profile A.
    await prefs.setString(
        key,
        jsonEncode([
          {
            'download': 'dl-x',
            'plugin': 'yt',
            'track': song('x').toJson(),
          }
        ]));

    getIt<AuthInterceptor>().setCredentials('jwt-z', 'Z');
    await ad.resumePending();

    // Nothing on this profile's list: no poll at all, not even one call.
    expect(ad.watching, isFalse);
    expect(repo.calls, isEmpty);
    // And A's list is not touched by another profile's start-up.
    expect(prefs.getString(key), isNotNull);
  });

  test('ciò che c\'è già sul telefono non viene riprendito', () async {
    final t = song('r3');
    final path = '${dir.path}/r3.m4a';
    File(path).writeAsBytesSync(List.filled(4096, 7));
    await DownloadsLocalIndex(prefs).markFetched(
      DownloadInfo(
        downloadId: 'dl-r3',
        pluginId: 'yt',
        mediaId: 'r3',
        title: 'Titolo r3',
        fileBytes: Int64(4096),
        container: 'm4a',
      ),
      localPath: path,
      profileId: 'A',
      fileBytes: 4096,
    );
    await prefs.setString(
        key,
        jsonEncode([
          {
            'download': 'dl-r3',
            'plugin': 'yt',
            'track': t.toJson(),
          }
        ]));

    await ad.resumePending();
    await settle();

    expect(repo.calls, isEmpty);
    expect(ad.watching, isFalse);
    // The copy is here: the row goes away at once.
    expect(prefs.getString(key), isNull);
  });
}