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
import 'package:pileus/features/downloads/device/device_downloads.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

final body = Uint8List.fromList(List.generate(40000, (i) => i % 251));
late HttpServer server;
int port = 0;

/// The server side of the download: streams, options, CreateDownload and
/// ListDownloads. The bytes themselves come from a real loopback HTTP server
/// (the binding's fake HttpClient answers 400), never from the internet.
class _Repo extends Fake implements MediaRepository {
  final calls = <String>[];
  final created = <CreateDownloadRequest>[];
  final cancelled = <String>[];
  final failCreate = <String, Object>{};
  final downloads = <DownloadInfo>[];
  DownloadOptionsResponse? options;
  String status = 'completed';
  double progress = 0.4;
  String error = '';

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
    return options ??
        DownloadOptionsResponse(
            available: true,
            variants: [DownloadVariant(id: 'v1', label: 'audio')]);
  }

  @override
  Future<DownloadInfo> createDownload(CreateDownloadRequest r) async {
    calls.add('create:${r.mediaId}');
    if (failCreate[r.mediaId] case final e?) throw e;
    created.add(r);
    final info = DownloadInfo(
      downloadId: 'dl-${r.mediaId}',
      pluginId: r.pluginId,
      mediaId: r.mediaId,
      title: r.title,
      status: status,
      progress: progress,
      error: error,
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
  Future<bool> cancelDownload(String downloadId) async {
    cancelled.add(downloadId);
    return true;
  }
}

AudioTrack song(String id, {String album = ''}) => AudioTrack(
    pluginId: 'yt',
    id: id,
    title: 'Titolo $id',
    cover: 'http://x/cover.jpg',
    album: album.isEmpty ? 'Album $id' : album);

AudioTrack episode(String id) => AudioTrack(
    pluginId: 'pod',
    id: id,
    title: 'Puntata $id',
    mediaType: 'podcast',
    showId: 'show-1',
    subtitle: 'Il podcast');

Future<void> _waitUntil(bool Function() done, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('timeout attendendo: $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  final ad = AudioDownloads.instance;
  late Directory dir;
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor()..setCredentials('jwt-a', 'A');
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(interceptor)
      ..registerSingleton<MediaRepository>(repo = _Repo());

    dir = await Directory.systemTemp.createTemp('pileus_audio_dl');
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
      ..pollInterval = const Duration(milliseconds: 10)
      ..maxPollFailures = 4;
  });

  tearDown(() async {
    await server.close(force: true);
    for (final d in repo.downloads) {
      await DeviceDownloads.instance.cancel(d.downloadId);
    }
    await dir.delete(recursive: true);
    await getIt.reset();
  });

  test('annullato sul server: finisce come errore, non resta in corso',
      () async {
    repo.status = 'canceled';
    await expectLater(
        ad.download(song('c1')), throwsA(isA<AudioDownloadException>()));
    expect(ad.state(song('c1')).phase, AudioDownloadPhase.failed);
    expect(ad.watching, isFalse);
  });

  test('due tocchi insieme fanno una richiesta sola', () async {
    await Future.wait([ad.download(song('c2')), ad.download(song('c2'))]);
    expect(repo.calls.where((c) => c == 'create:c2'), hasLength(1));
  });

  test('rimosso mentre scarica: torna assente, non fallito', () async {
    repo.status = 'running';
    final d = ad.download(song('c3'));
    await _waitUntil(() => ad.state(song('c3')).isInProgress, 'in corso');
    await ad.remove(song('c3'));
    await d;
    expect(ad.state(song('c3')).phase, AudioDownloadPhase.absent);
    expect(repo.cancelled, contains('dl-c3'));
  });

  test('scarica, copia sul telefono e poi non tiene nessun timer', () async {
    final t = song('a', album: 'Disco');
    await ad.download(t);

    expect(ad.state(t).phase, AudioDownloadPhase.downloaded);
    final path = ad.localPath(t);
    expect(path, isNotNull);
    expect(File(path!).existsSync(), isTrue);
    // Nothing is left polling once the file is here.
    expect(ad.watching, isFalse);

    // The request carries the track's own id and its display metadata.
    final r = repo.created.single;
    expect(r.pluginId, 'yt');
    expect(r.streamId, 'st-a');
    expect(r.variantId, 'v1');
    expect(r.mediaId, 'a');
    expect(r.title, 'Titolo a');
    expect(r.poster, 'http://x/cover.jpg');
    expect(r.seriesTitle, 'Disco');
    // A second tap does nothing: it is already on the device.
    await ad.download(t);
    expect(repo.created.length, 1);
  });

  test(
      'una puntata di podcast porta lo show come padre e il podcast come serie',
      () async {
    final t = episode('e1');
    await ad.download(t);
    final r = repo.created.single;
    expect(r.parentId, 'show-1');
    expect(r.seriesTitle, 'Il podcast');
  });

  test('lo stato passa da "sul server" con avanzamento a "scaricato"',
      () async {
    repo.status = 'running';
    repo.progress = 0.4;
    final t = song('b');
    final done = ad.download(t);
    await _waitUntil(
        () =>
            ad.state(t).phase == AudioDownloadPhase.onServer &&
            ad.state(t).progress == 0.4,
        'avanzamento dal server');
    expect(ad.watching, isTrue);

    repo.downloads.single.status = 'completed';
    await done;
    expect(ad.state(t).phase, AudioDownloadPhase.downloaded);
    expect(ad.watching, isFalse);
  });

  test('il server che dice "non scaricabile" lascia il suo motivo', () async {
    repo.options = DownloadOptionsResponse(
        available: false, unavailableReason: 'Solo in streaming');
    final t = song('c');
    await expectLater(
        ad.download(t),
        throwsA(isA<AudioDownloadException>()
            .having((e) => e.reason, 'reason', 'Solo in streaming')));
    expect(ad.state(t).error, 'Solo in streaming');
    expect(ad.state(t).phase, AudioDownloadPhase.failed);
    expect(repo.created, isEmpty);
    expect(ad.watching, isFalse);
  });

  test('downloadAll salta chi c\'è già e continua dopo un errore', () async {
    final a = song('a');
    final b = song('b');
    final c = song('c');
    await ad.download(a);
    repo.failCreate['b'] = 'il server ha rifiutato';

    await ad.downloadAll([a, b, c]);

    expect([for (final r in repo.created) r.mediaId], ['a', 'c']);
    expect(ad.state(b).phase, AudioDownloadPhase.failed);
    expect(ad.state(b).error, 'il server ha rifiutato');
    expect(ad.state(c).phase, AudioDownloadPhase.downloaded);
    expect(ad.watching, isFalse);
  });

  test('la copia è del profilo che l\'ha richiesta', () async {
    final t = song('d');
    await ad.download(t);
    expect(ad.localPath(t), isNotNull);

    getIt<AuthInterceptor>().setCredentials('jwt-b', 'B');
    expect(ad.localPath(t), isNull);
    expect(ad.state(t).phase, AudioDownloadPhase.absent);

    getIt<AuthInterceptor>().setCredentials('jwt-a', 'A');
    expect(ad.localPath(t), isNotNull);
  });

  test('la copia non parte per il profilo sbagliato e riprende al ritorno',
      () async {
    repo.status = 'running';
    final t = song('f');
    final done = ad.download(t);
    await _waitUntil(
        () => ad.state(t).phase == AudioDownloadPhase.onServer, 'sul server');

    // Il server termina mentre l'utente è passato al profilo B.
    getIt<AuthInterceptor>().setCredentials('jwt-b', 'B');
    repo.downloads.single.status = 'completed';
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(ad.localPath(t), isNull);
    expect(DeviceDownloads.instance.localCopies(), isEmpty);

    getIt<AuthInterceptor>().setCredentials('jwt-a', 'A');
    await done;
    expect(ad.localPath(t), isNotNull);
    expect(DeviceDownloads.instance.localCopies().single.profileId, 'A');
  });

  test('remove cancella il file e lo stato', () async {
    final t = song('e');
    await ad.download(t);
    final path = ad.localPath(t)!;
    await ad.remove(t);
    expect(File(path).existsSync(), isFalse);
    expect(ad.localPath(t), isNull);
    expect(ad.state(t).phase, AudioDownloadPhase.absent);
    // Un download già completato non viene annullato sul server.
    expect(repo.cancelled, isEmpty);
  });
}
