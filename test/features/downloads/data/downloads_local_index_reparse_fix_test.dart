import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show DownloadInfo;
import 'package:pileus/features/downloads/data/downloads_local_index.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Repository whose AckDownloadFetched stays in flight until the test lets
/// it through — the window where a second index instance writes the same
/// key (the page's cubit index acks while DeviceDownloads' index records).
class _StallingMediaRepository extends MediaRepository {
  _StallingMediaRepository(super.prefs, super.interceptor);

  final Completer<void> gate = Completer<void>();

  @override
  Future<bool> ackDownloadFetched(String downloadId) async {
    if (!gate.isCompleted) await gate.future;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Future<void> seed(DownloadsLocalIndex index, int n) async {
    for (var i = 0; i < n; i++) {
      await index.markFetched(
        DownloadInfo(downloadId: 'd$i', qualityLabel: '720p', title: 'T$i'),
        localPath: '/x/d$i.mkv',
        profileId: 'p1',
        fileBytes: 100,
      );
    }
  }

  test('one page rebuild parses the index once, not once per row', () async {
    final index = DownloadsLocalIndex(prefs);
    await seed(index, 300);

    // What downloads_page.dart does on every rebuild — and every 400 ms
    // while a copy runs (throttled onProgress -> notifyListeners):
    // _collect() lists the device's copies, then every row looks itself
    // up (localPathFor / hasQualityUpgrade). Each of those used to
    // re-decode the whole index, so a rebuild cost O(rows x index).
    index.recordFor('d0'); // warm-up: whatever parses now, parses once.

    final sw = Stopwatch()..start();
    final copies = index.localCopies('p1');
    expect(copies.length, 300);
    var upgrades = 0;
    for (final r in copies) {
      expect(index.recordFor(r.downloadId), isNotNull);
      if (index.hasQualityChanged(r.downloadId, '1080p')) upgrades++;
    }
    sw.stop();

    expect(upgrades, 300);
    expect(sw.elapsedMilliseconds, lessThan(250),
        reason: 'the rebuild re-parses the index once per row');
  });

  test('a write by another index on the same prefs stays visible', () async {
    final a = DownloadsLocalIndex(prefs);
    await a.markFetched(
      DownloadInfo(downloadId: 'd1', qualityLabel: '1080p'),
      localPath: '/x/d1.mkv',
      profileId: 'p1',
      fileBytes: 10,
    );
    final b = DownloadsLocalIndex(prefs);
    expect(b.recordFor('d1')?.localPath, '/x/d1.mkv');
  });

  test('a record written while another index acks is not lost', () async {
    final acking = DownloadsLocalIndex(prefs);
    final writing = DownloadsLocalIndex(prefs);
    await acking.markFetched(
      DownloadInfo(downloadId: 'd1', qualityLabel: '1080p'),
      localPath: '/x/d1.mkv',
      profileId: 'p1',
      fileBytes: 10,
    );
    final repo = _StallingMediaRepository(prefs, AuthInterceptor());

    // The page's syncPendingAcks is in flight (the cubit's own index)…
    final sync = acking.syncPendingAcks(repo);
    // …and a copy finishes through DeviceDownloads' index meanwhile.
    await writing.markFetched(
      DownloadInfo(downloadId: 'd2', qualityLabel: '1080p'),
      localPath: '/x/d2.mkv',
      profileId: 'p1',
      fileBytes: 10,
    );
    repo.gate.complete();
    await sync;

    // Acking re-reads before writing (downloads_local_index.dart's own
    // invariant): persisting a stale snapshot would lose d2 for good.
    expect(acking.recordFor('d1')!.acked, isTrue);
    expect(acking.recordFor('d2'), isNotNull);
    expect(acking.pendingAckIds(), ['d2']);
  });
}
