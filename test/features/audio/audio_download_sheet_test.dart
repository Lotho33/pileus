// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'dart:io';

import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_downloads.dart';
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/audio_actions.dart';
import 'package:pileus/features/downloads/data/downloads_local_index.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

const song = AudioTrack(
    pluginId: 'yt', id: 's1', title: 'Il brano', album: 'Il disco');

/// The server side of a download. Nothing here touches the internet: the
/// bytes of a real copy come from a loopback server in the other tests.
class _Repo extends Fake implements MediaRepository {
  final calls = <String>[];
  final downloads = <DownloadInfo>[];

  /// What the plugin says about this track: empty means it can be taken.
  String unavailable = '';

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
    return DownloadOptionsResponse(
      available: unavailable.isEmpty,
      unavailableReason: unavailable,
      variants: [DownloadVariant(id: 'v1', label: 'audio')],
    );
  }

  @override
  Future<DownloadInfo> createDownload(CreateDownloadRequest r) async {
    calls.add('create:${r.mediaId}');
    final info = DownloadInfo(
      downloadId: 'dl-${r.mediaId}',
      pluginId: r.pluginId,
      mediaId: r.mediaId,
      title: r.title,
      status: 'running',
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
  Future<bool> cancelDownload(String downloadId) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final ad = AudioDownloads.instance;
  final c = AudioController.instance;
  late Directory dir;
  late SharedPreferences prefs;
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    prefs = await SharedPreferences.getInstance();
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'anna'))
      ..registerSingleton<MediaRepository>(repo = _Repo());

    dir = Directory.systemTemp.createTempSync('pileus_sheet_dl');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async =>
          call.method == 'getApplicationSupportDirectory' ? dir.path : null,
    );

    ad
      ..resetForTest()
      ..pollInterval = const Duration(milliseconds: 10);
    MyList.instance.resetForTest();
    AudioPlaylists.instance.resetForTest();
    c.queue.clear();
  });

  tearDown(() async {
    ad.resetForTest();
    c.queue.clear();
    dir.deleteSync(recursive: true);
    await getIt.reset();
  });

  Future<void> sheet(WidgetTester tester, AudioTrack t) async {
    // TapGuard keeps one process-wide timestamp on the real clock: a sheet a
    // previous test opened would swallow this tap. runAsync steps outside the
    // FakeAsync zone, where the real clock does run.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)));
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showTrackSheet(context, t),
            child: const Text('apri il menu'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('apri il menu'));
    await tester.pumpAndSettle();
  }

  /// A widget test runs inside a `FakeAsync` zone: the clock (and with it
  /// the polling timer of [AudioDownloads]) only moves when [WidgetTester.pump]
  /// is given a duration.
  Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  /// Deleting a copy is real file I/O, and file I/O only finishes outside the
  /// FakeAsync zone a widget test body runs in: real time is given in short
  /// slices, with a pump in between so the sheet rebuilds on the new state,
  /// until [done] holds.
  Future<void> realIo(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 60 && !done(); i++) {
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 1));
    }
  }

  /// Stops the poll timer a started download armed: the binding looks for
  /// pending timers right after the test body, before the file's tearDown.
  Future<void> stopPolling(WidgetTester tester) async {
    ad.resetForTest();
    expect(ad.watching, isFalse);
  }

  /// A copy already on this phone, as an earlier run of the app left it.
  Future<void> onDevice(AudioTrack t) async {
    final path = '${dir.path}/s1.m4a';
    File(path).writeAsBytesSync(List.filled(4096, 7));
    await DownloadsLocalIndex(prefs).markFetched(
      DownloadInfo(
        downloadId: 'dl-s1',
        pluginId: 'yt',
        mediaId: 's1',
        title: 'Il brano',
        fileBytes: Int64(4096),
        container: 'm4a',
      ),
      localPath: path,
      profileId: 'anna',
      fileBytes: 4096,
    );
  }

  testWidgets('il menu del brano offre il download e dice cosa fa il server',
      (tester) async {
    await sheet(tester, song);
    expect(find.text('Scarica'), findsOneWidget);
    expect(find.text('Si ascolta anche senza rete'), findsOneWidget);

    await tester.tap(find.text('Scarica'));
    await pumpUntil(tester,
        () => find.text('In preparazione sul server').evaluate().isNotEmpty);

    // The row follows the server: the track is asked for, and the sheet
    // stays open to show what is happening.
    expect(repo.calls, contains('create:s1'));
    expect(find.text('In preparazione sul server'), findsOneWidget);
    expect(find.text('tra poco'), findsOneWidget);
    expect(find.text('Scarica'), findsNothing);
    expect(tester.takeException(), isNull);
    await stopPolling(tester);
  });

  testWidgets('ciò che è già sul telefono si rimette via dal menu',
      (tester) async {
    await onDevice(song);
    await sheet(tester, song);

    expect(find.text('Rimuovi download'), findsOneWidget);
    expect(find.text('È su questo telefono, si ascolta senza rete'),
        findsOneWidget);
    expect(find.text('Scarica'), findsNothing);

    await tester.tap(find.text('Rimuovi download'));
    await realIo(tester,
        () => find.text('Download tolto dal telefono').evaluate().isNotEmpty);
    await tester.pumpAndSettle();

    expect(find.text('Download tolto dal telefono'), findsOneWidget);
    expect(find.text('Scarica'), findsOneWidget);
    expect(File('${dir.path}/s1.m4a').existsSync(), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('un rifiuto del server si mostra con il suo testo',
      (tester) async {
    repo.unavailable = 'Solo con un abbonamento si scarica';
    await sheet(tester, song);

    await tester.tap(find.text('Scarica'));
    await pumpUntil(
        tester, () => find.text('Riprova a scaricare').evaluate().isNotEmpty);

    // The plugin's own words, in the row and in the SnackBar: nothing is
    // invented, and the download was never asked for.
    expect(find.text('Solo con un abbonamento si scarica'), findsWidgets);
    expect(find.text('Riprova a scaricare'), findsOneWidget);
    expect(repo.calls, isNot(contains('create:s1')));
    expect(tester.takeException(), isNull);
  });
}