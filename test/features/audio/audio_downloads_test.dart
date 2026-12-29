import 'dart:io';

import 'package:fixnum/fixnum.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/audio/audio_downloads.dart';
import 'package:pileus/features/audio/audio_session_handler.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/audio_actions.dart';
import 'package:pileus/features/audio/presentation/track_tile.dart';
import 'package:pileus/features/downloads/bloc/downloads_list_cubit.dart';
import 'package:pileus/features/downloads/device/device_downloads.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:shared_preferences/shared_preferences.dart';

AudioTrack _song(int i) => AudioTrack(
    pluginId: 'yt',
    id: 's$i',
    title: 'Canzone $i',
    subtitle: 'Banda',
    album: 'Disco',
    albumId: 'al');

class _Repo extends MediaRepository {
  _Repo(super.prefs, super.auth);
  final asked = <CreateDownloadsRequest>[];
  final deleted = <String>[];
  final list = <String, DownloadInfo>{};
  bool down = false;
  // Songs the source answers with an error, and the server's no to all.
  final broken = <String>{};
  String refusal = '';

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async {
    if (down) throw const GrpcError.unavailable();
    if (broken.contains(mediaId)) throw const GrpcError.internal('rotto');
    return StreamsResponse(sources: [
      if (mediaId != 's9') StreamSource(id: '$mediaId:aac', label: 'AAC'),
    ]);
  }

  @override
  Future<CreateDownloadsResponse> createDownloads(
      CreateDownloadsRequest r) async {
    if (refusal.isNotEmpty) throw GrpcError.resourceExhausted(refusal);
    asked.add(r);
    for (final i in r.items) {
      list['d-${i.mediaId}'] = DownloadInfo(
          downloadId: 'd-${i.mediaId}',
          pluginId: r.pluginId,
          mediaId: i.mediaId,
          title: i.title,
          status: 'queued');
    }
    return CreateDownloadsResponse(
        downloads: [for (final i in r.items) list['d-${i.mediaId}']!]);
  }

  @override
  Future<ListDownloadsResponse> listDownloads() async {
    if (down) throw const GrpcError.unavailable();
    return ListDownloadsResponse(downloads: list.values);
  }

  @override
  Future<bool> deleteDownload(String id) async {
    deleted.add(id);
    list.remove(id);
    return true;
  }

  @override
  Future<bool> ackDownloadFetched(String id) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final d = AudioDownloads.instance;
  final auth = AuthInterceptor();
  late _Repo repo;
  late Directory dir;
  late HttpServer server;

  setUp(() async {
    HttpOverrides.global = null;
    dir = await Directory.systemTemp.createTemp('audio_dl');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => dir.path);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) {
      r.response
        ..contentLength = 5
        ..add([1, 2, 3, 4, 5])
        ..close();
    });
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    auth.setCredentials('jwt', 'anna');
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(auth)
      ..registerSingleton<MediaRepository>(repo = _Repo(prefs, auth));
    d
      ..resetForTest()
      ..pollEvery = const Duration(milliseconds: 20);
  });
  tearDown(() async {
    d.resetForTest();
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  void ready(String id) => repo.list['d-$id'] = (repo.list['d-$id']!.clone()
    ..status = 'completed'
    ..container = 'm4a'
    ..fileBytes = Int64(5)
    ..fileUrl = 'http://127.0.0.1:${server.port}/$id');

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 150 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(ok(), isTrue);
  }

  test('a downloaded song has its cover here too, for the notification',
      () async {
    final cover = 'http://127.0.0.1:${server.port}/cover.jpg';
    AudioTrack withCover(int i) => AudioTrack(
        pluginId: 'yt', id: 's$i', title: 'Canzone $i', cover: cover);
    final a = withCover(1), b = withCover(2);
    // Only on the server: its address there.
    expect(AudioSessionHandler.artOf(a)!.scheme, 'http');

    d.request([a, b]);
    await until(() => repo.list.length == 2);
    ready('s1');
    ready('s2');
    await until(() => d.coverFor(a) != null && d.coverFor(b) != null);
    await server.close(force: true); // no network from here on
    final art = AudioSessionHandler.artOf(a)!;
    expect(art.scheme, 'file');
    expect(File(art.toFilePath()).existsSync(), isTrue);

    // One for the album: it goes with the last song that uses it.
    await d.remove(a);
    expect(File(art.toFilePath()).existsSync(), isTrue);
    await d.remove(b);
    expect(File(art.toFilePath()).existsSync(), isFalse);
  });

  test('a song downloaded before covers were kept gets one at the next start',
      () async {
    final t = AudioTrack(
        pluginId: 'yt',
        id: 's1',
        title: 'Canzone 1',
        cover: 'http://127.0.0.1:${server.port}/cover.jpg');
    d.request([t]);
    await until(() => repo.list.isNotEmpty);
    ready('s1');
    await until(() => d.coverFor(t) != null);
    await File(d.coverFor(t)!).delete();
    d.resetForTest();
    await d.resumePending();
    await until(() => d.coverFor(t) != null);
  });

  test('a song: asked for, copied here, played from here, taken away',
      () async {
    final t = _song(1);
    expect(d.request([t]), 1);
    expect(d.stateOf(t), AudioDownloadState.waiting);
    expect(d.request([t]), 0, reason: 'already on its way');
    await until(() => repo.asked.isNotEmpty);
    final item = repo.asked.single.items.single;
    expect((item.streamId, item.parentId, item.seriesTitle),
        ('s1:aac', 'al', 'Disco'));
    expect(d.fileFor(t), isNull);
    ready('s1');
    await until(() => d.stateOf(t) == AudioDownloadState.ready);
    final path = d.fileFor(t)!;
    expect(path, endsWith('.m4a'));
    expect(File(path).lengthSync(), 5);
    // With no server, after a restart.
    repo.down = true;
    d.resetForTest();
    expect(d.fileFor(t), path);
    expect(d.tracksOf('yt').single.album, 'Disco');
    // Another profile has its own.
    auth.setCredentials('jwt', 'bruno');
    expect(d.stateOf(t), AudioDownloadState.none);
    expect(d.tracksOf('yt'), isEmpty);
    auth.setCredentials('jwt', 'anna');
    await d.remove(t);
    expect(d.stateOf(t), AudioDownloadState.none);
    expect(File(path).existsSync(), isFalse);
    expect(repo.deleted, ['d-s1']);
  });

  test('a long playlist goes in pieces; one without a source fails alone',
      () async {
    expect(d.request([for (var i = 0; i < 45; i++) _song(i)]), 45);
    await until(() => repo.asked.length == 3);
    expect([for (final r in repo.asked) r.items.length], [19, 20, 5]);
    expect(d.stateOf(_song(9)), AudioDownloadState.failed);
    expect(d.stateOf(_song(44)), AudioDownloadState.waiting);
  });

  test('no server: it waits, and goes on after a restart', () async {
    repo.down = true;
    final t = _song(1);
    d.request([t]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(d.stateOf(t), AudioDownloadState.waiting);
    expect(repo.asked, isEmpty);
    d.resetForTest();
    repo.down = false;
    expect(d.stateOf(t), AudioDownloadState.waiting);
    await until(() => repo.asked.length == 1);
  });

  // L'utente: tolto un download dalle Impostazioni, nei brani «era tutto un po'
  // sballato» — il brano tornava «in attesa» invece che «non scaricato».
  group('taken away from the downloads page', () {
    late DownloadsListCubit page;
    setUp(() => page = DownloadsListCubit(repo));
    tearDown(() => page.close());

    Future<void> twoHere() async {
      d.request([_song(1), _song(2)]);
      await until(() => repo.list.length == 2);
      ready('s1');
      ready('s2');
      await until(() => [1, 2]
          .every((i) => d.stateOf(_song(i)) == AudioDownloadState.ready));
    }

    test('from this device: the song is not downloaded, the other stays',
        () async {
      await twoHere();
      var told = 0;
      void tell() => told++;
      d.addListener(tell);
      await page.removeLocal('d-s1');
      d.removeListener(tell);
      expect(told, greaterThan(0));
      expect(d.stateOf(_song(1)), AudioDownloadState.none);
      expect(d.stateOf(_song(2)), AudioDownloadState.ready);
      expect(d.tracksOf('yt').map((t) => t.id), ['s2']);
      // Nor does it come back by itself, now or at the next start.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      d.resetForTest();
      expect(d.stateOf(_song(1)), AudioDownloadState.none);
      // It can be asked for again.
      d.request([_song(1)]);
      expect(d.stateOf(_song(1)), AudioDownloadState.waiting);
    });

    test('from the server only: the one on this device still counts',
        () async {
      await twoHere();
      await page.deleteDownload('d-s1');
      expect(d.stateOf(_song(1)), AudioDownloadState.ready);
      await page.removeLocal('d-s1');
      expect(d.stateOf(_song(1)), AudioDownloadState.none);
    });

    test('before it got here: not waited for, and no failure shown', () async {
      d.request([_song(1), _song(2), _song(3)]);
      await until(() => repo.list.length == 3);
      await page.deleteDownload('d-s1');
      await page.cancelCopy('d-s2');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(d.stateOf(_song(1)), AudioDownloadState.none);
      expect(d.stateOf(_song(2)), AudioDownloadState.none);
      expect(d.stateOf(_song(3)), AudioDownloadState.waiting);
    });

    test('and from the song: gone from the downloads page too', () async {
      await twoHere();
      await d.remove(_song(1));
      expect(repo.list.keys, ['d-s2']);
      expect(DeviceDownloads.instance.localCopies().map((r) => r.mediaId),
          ['s2']);
    });
  });

  test('given up by the server: said, and can be asked again', () async {
    final t = _song(1);
    d.request([t]);
    await until(() => repo.asked.isNotEmpty);
    repo.list['d-s1'] = repo.list['d-s1']!.clone()..status = 'failed';
    await until(() => d.stateOf(t) == AudioDownloadState.failed);
    expect(d.request([t]), 1);
    await until(() => repo.asked.length == 2);
  });

  test('an album is listed in its own order, the last request first', () {
    d.request([_song(1), _song(2), _song(3)]);
    d.request([_song(7), _song(8)]);
    List<String> ids() => [for (final t in d.tracksOf('yt')) t.id];
    expect(ids(), ['s7', 's8', 's1', 's2', 's3']);
    d.resetForTest(); // a restart
    expect(ids(), ['s7', 's8', 's1', 's2', 's3']);
  });

  test('a song that answers with an error doesn\'t hold back the others',
      () async {
    repo.broken.add('s1');
    d.request([_song(1), _song(2)]);
    await until(() => repo.asked.isNotEmpty);
    expect(repo.asked.first.items.single.mediaId, 's2');
    await until(() => d.stateOf(_song(1)) == AudioDownloadState.failed);
    expect(d.errorOf(_song(1)), 'rotto');
    expect(d.stateOf(_song(2)), AudioDownloadState.waiting);
  });

  test('the server says no: it stops asking, and its reason is kept', () async {
    repo.refusal = 'Spazio finito';
    d.request([_song(1)]);
    await until(() => d.stateOf(_song(1)) == AudioDownloadState.failed);
    d.resetForTest(); // a restart
    expect(d.errorOf(_song(1)), 'Spazio finito');
    repo.refusal = '';
    expect(d.request([_song(1)]), 1);
    await until(() => repo.asked.length == 1);
    expect(d.errorOf(_song(1)), '');
  });

  test('left halfway: it goes on once the profile is in', () async {
    repo.down = true;
    d.request([_song(1)]);
    d.resetForTest();
    repo.down = false;
    await d.resumePending();
    await until(() => repo.asked.length == 1);
  });

  testWidgets('the menu offers it only where the plugin does', (tester) async {
    d.pollEvery = const Duration(minutes: 1);
    final t = _song(1);
    Future<void> menu() async {
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TrackTile(
                    track: t, onMenu: () => showTrackSheet(context, t))))));
    await menu();
    expect(find.text('Scarica'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 700)));
    PluginKinds.of(
        PluginInfo(pluginId: 'yt', capabilities: ['music', 'download']));
    await menu();
    await tester.tap(find.text('Scarica'));
    await tester.pumpAndSettle();
    expect(find.text('Download avviato'), findsOneWidget);
    expect(find.byIcon(Icons.downloading_rounded), findsOneWidget);
    d.resetForTest();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
