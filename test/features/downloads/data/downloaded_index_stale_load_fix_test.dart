// Regression: una listDownloads già in volo che risponde DOPO markRequested
// riassegnava `_server` dall'zero con la risposta (calcolata dal server prima
// che il download fosse in coda), cancellando la marca «Scaricato» appena
// messa — e `_at` veniva aggiornato comunque, così per i 20 s di [_ttl]
// `refresh()` usciva subito e il pulsante non tornava.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show DownloadInfo, ListDownloadsResponse;
import 'package:pileus/features/downloads/data/downloaded_index.dart';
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
}
