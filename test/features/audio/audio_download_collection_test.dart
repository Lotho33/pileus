// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/perf_profile.dart' show tvUi;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_downloads.dart';
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/audio_actions.dart';
import 'package:pileus/features/audio/presentation/audio_collection_screen.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

CatalogItem _album() => CatalogItem(
    id: 'MPRE1',
    title: 'Un album',
    mediaType: 'music',
    isDir: true,
    extra: const [MapEntry('kind', 'album'), MapEntry('plot', 'Artista 1')]);

CatalogItem _podcast() => CatalogItem(
    id: 'SH1', title: 'Un podcast', mediaType: 'podcast', isDir: true);

CatalogItem _song(int i) => CatalogItem(
        id: 's$i',
        title: 'Canzone numero $i',
        mediaType: 'music',
        extra: const [
          MapEntry('kind', 'song'),
          MapEntry('artist', 'Artista 1'),
          MapEntry('duration', '200'),
        ]);

/// The server side, all fake: no request leaves the test.
class _Repo extends Fake implements MediaRepository {
  final calls = <String>[];
  final lists = <String, Playlist>{};
  final jobs = <DownloadInfo>[];

  /// What the plugin answers about a track: empty means it can be taken.
  String unavailable = '';
  bool refuse = false;

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse(items: [for (var i = 0; i < 3; i++) _song(i)]);

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(
          item: CatalogItem(
              id: mediaId, title: 'Un podcast', mediaType: 'podcast'));

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
          {bool forceRefresh = false}) async =>
      StreamsResponse(
          sources: [StreamSource(id: 'st-$mediaId', label: 'Audio')]);

  @override
  Future<DownloadOptionsResponse> getDownloadOptions(
          String pluginId, String streamId) async =>
      DownloadOptionsResponse(
        available: !refuse && unavailable.isEmpty,
        unavailableReason: unavailable,
        variants: [DownloadVariant(id: 'v1', label: 'audio')],
      );

  @override
  Future<DownloadInfo> createDownload(CreateDownloadRequest r) async {
    calls.add('create:${r.mediaId}');
    if (refuse) {
      throw const GrpcError.custom(
          StatusCode.permissionDenied, 'Solo in streaming con questo plugin');
    }
    final job = DownloadInfo(
      downloadId: 'dl-${r.mediaId}',
      pluginId: r.pluginId,
      mediaId: r.mediaId,
      title: r.title,
      status: 'running',
      container: 'm4a',
    );
    jobs.add(job);
    return job;
  }

  @override
  Future<ListDownloadsResponse> listDownloads() async =>
      ListDownloadsResponse(downloads: jobs);

  @override
  Future<bool> cancelDownload(String downloadId) async => true;

  @override
  Future<Playlist> getPlaylist(String id) async =>
      lists[id] ?? (throw const GrpcError.notFound());

  @override
  Future<Playlist> savePlaylist(Playlist p, {bool setItems = false}) async {
    final now = p.id.isEmpty ? (p.clone()..id = 'p1') : lists[p.id]!;
    if (setItems) {
      now.items
        ..clear()
        ..addAll(p.items);
    }
    return lists[now.id] = now;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final ad = AudioDownloads.instance;
  final c = AudioController.instance;
  final playlists = AudioPlaylists.instance;
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'anna'))
      ..registerSingleton<MediaRepository>(repo = _Repo());
    tvUi = false;
    ad
      ..resetForTest()
      ..pollInterval = const Duration(milliseconds: 10);
    playlists.resetForTest();
    c.queue.clear();
  });

  tearDown(() async {
    tvUi = false;
    ad.resetForTest();
    c.queue.clear();
    await getIt.reset();
  });

  Future<void> show(WidgetTester tester, Widget w) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(BlocProvider(
      create: (_) => ContinueWatchingBloc(getIt<MediaRepository>()),
      child: MaterialApp(
        theme: AppTheme.dark(),
        debugShowCheckedModeBanner: false,
        home: w,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('la pagina di un album offre "Scarica tutto"', (tester) async {
    await show(tester, AudioCollectionScreen(pluginId: 'yt', item: _album()));
    expect(find.text('Canzone numero 0'), findsWidgets);
    expect(find.byTooltip('Scarica tutto'), findsOneWidget);

    await tester.tap(find.byTooltip('Scarica tutto'));
    for (var i = 0;
        i < 20 && !find.byTooltip('Download in corso').evaluate().isNotEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }

    // One album, one server job: the rest waits its turn.
    expect(repo.calls, ['create:s0']);
    expect(find.byTooltip('Scarica tutto'), findsNothing);
    expect(find.byTooltip('Download in corso'), findsOneWidget);
    expect(tester.takeException(), isNull);
    ad.resetForTest();
  });

  testWidgets('una playlist sua si scarica tutta come un album',
      (tester) async {
    final made = await playlists.create('yt', 'Le mie',
        [for (var i = 0; i < 3; i++) AudioTrack.fromItem('yt', _song(i))]);
    expect(made, isNotNull);
    await show(tester, AudioCollectionScreen.own('yt', made!.id));
    expect(find.text('Canzone numero 0'), findsWidgets);
    expect(find.byTooltip('Scarica tutto'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('un podcast si scarica episodio per episodio', (tester) async {
    await show(tester, AudioCollectionScreen(pluginId: 'yt', item: _podcast()));
    await tester.pump(const Duration(milliseconds: 300));
    // The show's own page has no "all of it": the rows below do, one by one.
    expect(find.byTooltip('Scarica tutto'), findsNothing);
    expect(find.byType(DownloadAllButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('"Scarica tutto" mostra il testo del server quando rifiuta',
      (tester) async {
    repo.unavailable = 'Solo in streaming con questo plugin';
    await show(tester, AudioCollectionScreen(pluginId: 'yt', item: _album()));

    await tester.tap(find.byTooltip('Scarica tutto'));
    await tester.pumpAndSettle();

    // The plugin's own words, not a generic error.
    expect(find.text('Solo in streaming con questo plugin'), findsWidgets);
    expect(repo.calls, isEmpty);
    expect(tester.takeException(), isNull);
    // The SnackBar's own timer, run out so the test leaves nothing behind.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('dove il telefono non tiene i file non si offre niente',
      (tester) async {
    tvUi = true;
    expect(ad.offersDownload, isFalse);
    await show(tester, AudioCollectionScreen(pluginId: 'yt', item: _album()));
    expect(find.byTooltip('Scarica tutto'), findsNothing);

    // Same for the track menu: no "Scarica" entry at all.
    final t = AudioTrack.fromItem('yt', _song(0));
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
    // TapGuard keeps one timestamp on the real clock.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)));
    await tester.tap(find.text('apri il menu'));
    await tester.pumpAndSettle();
    expect(find.text('Scarica'), findsNothing);
    expect(find.text('Rimuovi download'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
