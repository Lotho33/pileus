import 'dart:async';
import 'dart:io';

import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show DownloadInfo;
import 'package:pileus/features/downloads/data/downloads_local_index.dart';
import 'package:pileus/features/downloads/device/device_downloads.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// AckDownloadFetched succeeds at once: the copy's bookkeeping is what this
/// file is about, not the RPC that follows it.
class _AckingMediaRepository extends MediaRepository {
  _AckingMediaRepository(super.prefs, super.interceptor);

  @override
  Future<bool> ackDownloadFetched(String downloadId) async => true;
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

/// A copy onto the device is filed under the profile that asked for it, even
/// when the user switches profile while the bytes are still arriving: the
/// local list is "questo profilo" only (downloads_local_index.dart), so a
/// record stamped with the profile active at the END would hand the copy to
/// the family profile and hide it from the one who queued it.
void main() {
  // Real HttpServer on loopback: the binding's fake HttpClient answers 400.
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  final body = Uint8List.fromList(List.generate(50000, (i) => i % 251));
  late HttpServer server;
  late Directory dir;
  late Completer<void> requestStarted;
  late Completer<void> gate;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor();
    interceptor.setCredentials('jwt-a', 'A');
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(interceptor)
      ..registerSingleton<MediaRepository>(
          _AckingMediaRepository(prefs, interceptor));

    dir = await Directory.systemTemp.createTemp('pileus_dl_profile');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async =>
          call.method == 'getApplicationSupportDirectory' ? dir.path : null,
    );

    // The server holds the response open until the test lets it through, so
    // the copy is provably still running while the profile changes.
    requestStarted = Completer<void>();
    gate = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requestStarted.complete();
      await gate.future;
      req.response
        ..statusCode = HttpStatus.ok
        ..contentLength = body.length
        ..add(body);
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
        fileBytes: Int64(body.length),
        container: 'mkv',
        qualityLabel: '1080p',
      );

  test(
      'una copia che termina dopo il cambio profilo resta del profilo che '
      'l\'ha richiesta', () async {
    final device = DeviceDownloads.instance;
    final index = DownloadsLocalIndex(getIt<SharedPreferences>());
    final interceptor = getIt<AuthInterceptor>();

    device.start(info('flip1'));
    await requestStarted.future;
    // The user opens the profile menu and moves to B while it copies.
    interceptor.setCredentials('jwt-b', 'B');
    gate.complete();

    await _waitUntil(() => index.recordFor('flip1') != null, 'copia finita');

    expect(index.recordFor('flip1')!.profileId, 'A');
    // B's downloads page must not show a copy it never asked for…
    expect(device.localCopies(), isEmpty);
    // …and A's still must.
    interceptor.setCredentials('jwt-a', 'A');
    expect(device.localCopies().map((r) => r.downloadId), ['flip1']);
  });

  test('una copia che non cambia profilo resta attribuita al profilo attivo',
      () async {
    final device = DeviceDownloads.instance;
    final index = DownloadsLocalIndex(getIt<SharedPreferences>());

    device.start(info('same1'));
    await requestStarted.future;
    gate.complete();

    await _waitUntil(() => index.recordFor('same1') != null, 'copia finita');

    expect(index.recordFor('same1')!.profileId, 'A');
    expect(device.localCopies().map((r) => r.downloadId), ['same1']);
  });
}
