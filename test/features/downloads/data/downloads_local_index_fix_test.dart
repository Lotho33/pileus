import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show DownloadInfo;
import 'package:pileus/features/downloads/data/downloads_local_index.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Repository whose AckDownloadFetched stays in flight until the test lets
/// it through — the slow Wi-Fi / slow server window where a second copy
/// finishes and writes to the index.
class _StallingMediaRepository extends MediaRepository {
  _StallingMediaRepository(super.prefs, super.interceptor);

  final Completer<void> gate = Completer<void>();
  final List<String> ackedCalls = [];

  @override
  Future<bool> ackDownloadFetched(String downloadId) async {
    ackedCalls.add(downloadId);
    if (!gate.isCompleted) await gate.future;
    return true;
  }
}

Future<void> _mark(DownloadsLocalIndex index, String id, String path) =>
    index.markFetched(
      DownloadInfo(downloadId: id, qualityLabel: '1080p', title: 'T $id'),
      localPath: path,
      profileId: 'p1',
      fileBytes: 100,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('DownloadsLocalIndex — writes while a sync is in flight', () {
    test('a copy recorded while syncPendingAcks is in flight survives',
        () async {
      final index = DownloadsLocalIndex(prefs);
      await _mark(index, 'd1', '/x/d1.mkv');
      final repo = _StallingMediaRepository(prefs, AuthInterceptor());

      // E1's ack is waiting on the RPC…
      final sync = index.syncPendingAcks(repo);
      // …and meanwhile the next copy finishes and records itself.
      await _mark(index, 'd2', '/x/d2.mkv');
      repo.gate.complete();
      await sync;

      expect(repo.ackedCalls, ['d1']);
      expect(index.recordFor('d1')!.acked, isTrue);
      // d2 was written to disk: losing its record means the app can neither
      // list nor play it offline, and it never gets acked.
      expect(index.recordFor('d2'), isNotNull);
      expect(index.recordFor('d2')!.localPath, '/x/d2.mkv');
      expect(index.pendingAckIds(), ['d2']);
    });

    test(
        'a local copy removed while syncPendingAcks is in flight stays '
        'removed', () async {
      final index = DownloadsLocalIndex(prefs);
      await _mark(index, 'd1', '/x/d1.mkv');
      final repo = _StallingMediaRepository(prefs, AuthInterceptor());

      final sync = index.syncPendingAcks(repo);
      // "Rimuovi dal dispositivo" runs while the ack is in flight.
      await index.remove('d1');
      repo.gate.complete();
      await sync;

      // No zombie record pointing at a deleted file (which would also be
      // acked as if it were still on the device).
      expect(index.recordFor('d1'), isNull);
      expect(index.localCopies('p1'), isEmpty);
    });
  });
}
