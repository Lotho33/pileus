// Regression: `DownloadedIndex.has()` rispondeva dal ramo lento (contenuto
// non scaricato, cioè quasi ogni riga di una pagina serie) rifacendo per
// chiave l' giro completo dell'indice locale: lista di tutti i record +
// ordinamento + un `File.existsSync()` sincrono per record, sull'isolate
// della UI. Con 200 record una stagione di 20 righe costava ~14 ms solo in
// questi check, e ogni `refresh()` (che fa `notifyListeners()`) lo ripeteva.
//
// La misura è relativa, non assoluta: 200 `has()` su media mai scaricati non
// devono costare quasi quanto 200 giri completi di `localCopies()` — è
// proprio il giro completo che non va rifatto per pulsante.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show DownloadInfo, ListDownloadsResponse;
import 'package:pileus/features/downloads/data/downloaded_index.dart';
import 'package:pileus/features/downloads/data/downloads_local_index.dart';
import 'package:pileus/features/downloads/device/device_downloads.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _n = 200;

class _EmptyMediaRepository implements MediaRepository {
  @override
  Future<ListDownloadsResponse> listDownloads() async =>
      ListDownloadsResponse(downloads: const []);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton(await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'prof-1'));
    getIt.registerSingleton<MediaRepository>(_EmptyMediaRepository());
    dir = Directory.systemTemp.createTempSync('downloaded_index_has');
  });

  tearDown(() async {
    dir.deleteSync(recursive: true);
    await getIt.reset();
  });

  /// [_n] copie reali su disco per il profilo attivo: il caso in cui ogni
  /// `has()` passa dal ramo lento con un indice pieno dietro.
  Future<void> seedCopies() async {
    final index = DownloadsLocalIndex(getIt<SharedPreferences>());
    for (var i = 0; i < _n; i++) {
      final f = File('${dir.path}/d$i.mkv')
        ..writeAsBytesSync(List.filled(64, 0));
      await index.markFetched(
        DownloadInfo(
          downloadId: 'd$i',
          pluginId: 'example.series',
          mediaId: 'ep$i',
          qualityLabel: '720p',
        ),
        localPath: f.path,
        profileId: 'prof-1',
        fileBytes: 64,
      );
    }
    DeviceDownloads.instance.localCopies(); // warm-up
  }

  test('una riga non scaricata non rifà il giro completo dell’indice',
      () async {
    await seedCopies();

    final full = Stopwatch()..start();
    for (var i = 0; i < _n; i++) {
      DeviceDownloads.instance.localCopies();
    }
    final fullUs = full.elapsedMicroseconds;

    final sw = Stopwatch()..start();
    for (var i = 0; i < _n; i++) {
      expect(DownloadedIndex.instance.has('other.plugin', 'missing$i'),
          isFalse);
    }
    sw.stop();

    expect(sw.elapsedMicroseconds, lessThan(fullUs ~/ 3),
        reason: '$_n has() su media mai scaricati = ${sw.elapsedMicroseconds}'
            'us, contro ${fullUs}us per $_n giri completi di localCopies()');
  });

  test('le copie sul dispositivo rispondono sempre a has()', () async {
    await seedCopies();

    expect(DownloadedIndex.instance.has('example.series', 'ep7'), isTrue);
    expect(DownloadedIndex.instance.has('example.series', 'ep200'), isFalse);
    expect(DownloadedIndex.instance.has('example.movie', 'ep7'), isFalse);

    // Una copia il cui file è stato cancellato non conta più.
    File('${dir.path}/d9.mkv').deleteSync();
    expect(DownloadedIndex.instance.has('example.series', 'ep9'), isFalse);
    expect(DownloadedIndex.instance.has('example.series', 'ep10'), isTrue);
  });
}