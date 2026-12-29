import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/audio/audio_downloads.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/downloads/device/device_downloads.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

AudioTrack _song() => const AudioTrack(
    pluginId: 'yt',
    id: 's1',
    title: 'Canzone 1',
    album: 'Disco',
    albumId: 'al');

/// A server that says «completed» without ever handing over a file.
class _Repo extends MediaRepository {
  _Repo(super.prefs, super.auth);
  final list = <String, DownloadInfo>{};
  int listCalls = 0;

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(
          sources: [StreamSource(id: '$mediaId:aac', label: 'AAC')]);

  @override
  Future<CreateDownloadsResponse> createDownloads(
      CreateDownloadsRequest r) async {
    for (final i in r.items) {
      list['d-${i.mediaId}'] = DownloadInfo(
          downloadId: 'd-${i.mediaId}',
          pluginId: r.pluginId,
          mediaId: i.mediaId,
          title: i.title,
          status: 'completed');
    }
    return CreateDownloadsResponse(downloads: list.values);
  }

  @override
  Future<ListDownloadsResponse> listDownloads() async {
    listCalls++;
    return ListDownloadsResponse(downloads: list.values);
  }

  @override
  Future<bool> deleteDownload(String id) async => list.remove(id) != null;

  @override
  Future<bool> ackDownloadFetched(String id) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final d = AudioDownloads.instance;
  final auth = AuthInterceptor();
  late _Repo repo;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('audio_dl_nourl');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => dir.path);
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
    await dir.delete(recursive: true);
  });

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 300 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(ok(), isTrue, reason: 'the poll never got there');
  }

  test(
      'a completed server download with no file_url fails, and does not go '
      'on for ever', () async {
    final t = _song();
    d.request([t]);
    await until(() => repo.list.isNotEmpty);
    expect(repo.list['d-s1']!.fileUrl, isEmpty,
        reason: 'the state the server really answers with');

    await until(() => d.stateOf(t) == AudioDownloadState.failed);
    // No copy was ever queued, so there is no record to count on.
    expect(DeviceDownloads.instance.transferFor('d-s1'), isNull);
    expect(d.errorOf(t), isNotEmpty, reason: 'the user is told something');
    expect(d.fileFor(t), isNull);
    // Still listed, now as a failure the user can ask for again.
    expect(d.tracksOf('yt'), [t]);
    expect(d.request([t]), 1, reason: 'can be asked again');
  });
}
