// Regression: una listDownloads già in volo che risponde DOPO markRequested
// riassegnava `_server` dall'zero con la risposta (calcolata dal server prima
// che il download fosse in coda), cancellando la marca «Scaricato» appena
// messa — e `_at` veniva aggiornato comunque, così per i 20 s di [_ttl]
// `refresh()` usciva subito e il pulsante non tornava.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show DownloadInfo, ListDownloadsResponse;
import 'package:pileus/features/downloads/bloc/downloads_list_cubit.dart';
import 'package:pileus/features/downloads/data/downloaded_index.dart';
import 'package:pileus/features/downloads/device/device_downloads.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// [MediaRepository] il cui listDownloads resta appeso a un gate aperto a mano:
/// così si può fare qualcosa *mentre* la lista è in volo.
class _GatedDownloadsRepository implements MediaRepository {
  final List<Completer<ListDownloadsResponse>> gates = [];

  @override
  Future<ListDownloadsResponse> listDownloads() {
    final c = Completer<ListDownloadsResponse>();
    gates.add(c);
    return c.future;
  }

  @override
  Future<bool> deleteDownload(String id) async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ListDownloadsResponse _answer(List<DownloadInfo> downloads) =>
    ListDownloadsResponse(downloads: downloads);

DownloadInfo _downloaded(String pluginId, String mediaId) => DownloadInfo(
      downloadId: '$pluginId/$mediaId',
      pluginId: pluginId,
      mediaId: mediaId,
      status: 'queued',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _GatedDownloadsRepository repo;

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton(await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'prof-1'));
    repo = _GatedDownloadsRepository();
    getIt.registerSingleton<MediaRepository>(repo);
  });

  tearDown(() async => getIt.reset());

  test(
      'la marca di markRequested sopravvive a una lista in volo che '
      'risponde dopo', () async {
    // 1. la scheda chiama refresh(): la richiesta parte e resta aperta.
    final inflight = DownloadedIndex.instance.refresh();
    expect(repo.gates.length, 1);

    // 2. l'utente preme Scarica prima che la risposta arrivi.
    DownloadedIndex.instance.markRequested('example.series', ['ep-5']);
    expect(DownloadedIndex.instance.has('example.series', 'ep-5'), isTrue);

    // 3. il server risponde con la lista calcolata prima della coda: vuota.
    repo.gates.single.complete(_answer(const []));
    await inflight;

    // 4. la marca non deve essere cancellata, e il TTL non deve nascondere
    // la perdita: un refresh() entro i 20 s non richiama il repository.
    expect(DownloadedIndex.instance.has('example.series', 'ep-5'), isTrue);
    await DownloadedIndex.instance.refresh();
    expect(repo.gates.length, 1);
    expect(DownloadedIndex.instance.has('example.series', 'ep-5'), isTrue);
  });

  test(
      'una voce non più riportata dal server non viene resuscitata dalla '
      'merge delle marche in volo', () async {
    final first = DownloadedIndex.instance.refresh(force: true);
    repo.gates.single
        .complete(_answer([_downloaded('example.series', 'ep-1')]));
    await first;
    expect(DownloadedIndex.instance.has('example.series', 'ep-1'), isTrue);

    // Seconda lista, senza marche in volo: la voce non più riportata va via.
    final second = DownloadedIndex.instance.refresh(force: true);
    repo.gates[1].complete(_answer(const []));
    await second;
    expect(DownloadedIndex.instance.has('example.series', 'ep-1'), isFalse);
  });

  // L'utente: tolto dalle Impostazioni, deve sparire anche dai dettagli.
  test('eliminato dalla pagina Download: i dettagli aperti lo sanno subito',
      () async {
    // Dove starebbe una copia a metà, che se ne va col download.
    final dir = Directory.systemTemp.createTempSync('dl_index');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => dir.path);
    final index = DownloadedIndex.instance;
    final first = index.refresh(force: true);
    repo.gates.single.complete(_answer([
      _downloaded('example.series', 'ep-1'),
      _downloaded('example.series', 'ep-2'),
    ]));
    await first;
    // Una lettura partita prima dell'eliminazione, ancora in viaggio.
    final late = index.refresh(force: true);
    var told = 0;
    void tell() => told++;
    index.addListener(tell);
    addTearDown(() => index.removeListener(tell));

    final page = DownloadsListCubit(repo);
    addTearDown(page.close);
    final deleting = page.deleteDownload('example.series/ep-1');
    await pumpEventQueue();
    repo.gates[2].complete(_answer([_downloaded('example.series', 'ep-2')]));
    await deleting;
    expect(told, greaterThan(0));
    expect(index.has('example.series', 'ep-1'), isFalse);
    expect(index.has('example.series', 'ep-2'), isTrue);

    // La risposta vecchia non lo riporta indietro.
    repo.gates[1].complete(_answer([
      _downloaded('example.series', 'ep-1'),
      _downloaded('example.series', 'ep-2'),
    ]));
    await late;
    expect(index.has('example.series', 'ep-1'), isFalse);
  });

  test('una copia tolta dal dispositivo avvisa i dettagli aperti', () {
    final index = DownloadedIndex.instance;
    var told = 0;
    void tell() => told++;
    index.addListener(tell);
    DeviceDownloads.instance.copies.value++;
    index.removeListener(tell);
    expect(told, 1);
  });
}
