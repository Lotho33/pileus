// Regression test for the reported problem: an interrupted copy leaves a
// `.part` on the device that no screen can ever name again. A failed copy
// writes no local record (device_downloads.dart marks one only after a
// complete file), so `_collect` in downloads_page.dart renders no row for
// that download once the server's copy is gone — the bytes sit in
// `<support>/offline/<id>.part` with no button and no list entry pointing at
// them, and only wiping the app data recovers the space.
//
// Keeping the partial while the download is still on the server is the
// documented behaviour (device_files_io.dart: "fail, the .part stays and the
// next try resumes from it"), so the fix does not delete it on failure: it
// drops it when the download leaves the server, where nothing can resume it.
import 'dart:io';

import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show DownloadInfo, ListDownloadsResponse;
import 'package:pileus/features/downloads/bloc/downloads_list_cubit.dart';
import 'package:pileus/features/downloads/data/downloads_local_index.dart';
import 'package:pileus/features/downloads/device/device_downloads.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The server answers with less than the download claims: the copy fails on
/// the size check in fetchToFile and the bytes it did get stay in the .part.
const _served = 40000;
const _expected = 100000;

/// Scripted [MediaRepository]: the delete is accepted (the row goes away for
/// good) and the server list is empty.
class _ScriptedMediaRepository extends MediaRepository {
  _ScriptedMediaRepository(super.prefs, super.interceptor);

  final List<String> deleted = [];

  @override
  Future<bool> deleteDownload(String downloadId) async {
    deleted.add(downloadId);
    return true;
  }

  @override
  Future<ListDownloadsResponse> listDownloads() async =>
      ListDownloadsResponse();
}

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
  // Real HttpServer on loopback: the binding's fake HttpClient answers 400.
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  late HttpServer server;
  late Directory dir;
  late SharedPreferences prefs;
  late _ScriptedMediaRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor();
    interceptor.setCredentials('jwt-a', 'A');
    repo = _ScriptedMediaRepository(prefs, interceptor);
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(interceptor)
      ..registerSingleton<MediaRepository>(repo);

    dir = await Directory.systemTemp.createTemp('pileus_dl_orphan');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async =>
          call.method == 'getApplicationSupportDirectory' ? dir.path : null,
    );

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response
        ..statusCode = HttpStatus.ok
        ..contentLength = _served
        ..add(Uint8List.fromList(List.filled(_served, 7)));
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await dir.delete(recursive: true);
    await getIt.reset();
  });

  DownloadInfo info(String id) => DownloadInfo(
        downloadId: id,
        pluginId: 'p',
        mediaId: 'm-$id',
        title: 'Film $id',
        fileUrl: 'http://127.0.0.1:${server.port}/downloads/file.mkv?sig=x',
        fileBytes: Int64(_expected),
        container: 'mkv',
        qualityLabel: '1080p',
      );

  File partOf(String id) => File('${dir.path}/offline/$id.part');

  /// Runs a copy until it fails on the size check.
  Future<void> failedCopy(DeviceDownloads device, String id) => _waitUntil(
      () => (device.transferFor(id)?.error ?? '').isNotEmpty, 'copia fallita');

  test(
      'cancellare il download dal server porta con sé il `.part` di una '
      'copia interrotta', () async {
    final device = DeviceDownloads.instance;
    device.start(info('orphan1'));
    await failedCopy(device, 'orphan1');

    final part = partOf('orphan1');
    // The bytes are on the disk and nothing lists them: no local record for
    // a copy that never completed.
    expect(part.existsSync(), isTrue);
    expect(part.lengthSync(), _served);
    expect(device.localPathFor('orphan1'), isNull);
    expect(device.localCopies(), isEmpty);

    // The user gives up: "Elimina" on the row, the download goes from the
    // server (downloads_page.dart and the TV screen both go through here).
    final cubit =
        DownloadsListCubit(repo, localIndex: DownloadsLocalIndex(prefs));
    addTearDown(cubit.close);
    await cubit.deleteDownload('orphan1');
    expect(repo.deleted, ['orphan1']);

    // Before the fix the 40 KB stayed there for good, unnamed by any screen.
    expect(part.existsSync(), isFalse);
  });

  test(
      'una copia interrotta conserva il `.part` finché il download è ancora '
      'sul server (la ripresina funziona)', () async {
    final device = DeviceDownloads.instance;
    device.start(info('keep1'));
    await failedCopy(device, 'keep1');

    expect(partOf('keep1').existsSync(), isTrue);

    // "Annulla la copia" is the only way it goes away while the download is
    // still there.
    await device.cancel('keep1');
    expect(partOf('keep1').existsSync(), isFalse);
  });
}
