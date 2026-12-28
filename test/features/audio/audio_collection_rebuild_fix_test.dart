// Regression test for the two full rebuilds of AudioCollectionScreen:
//
//  * CoverTint's 450 ms fade rebuilt the header and the whole list at every
//    step, because the screen builds them inside its builder instead of taking
//    them out of it -- the `child:` every other CoverTint user passes;
//  * the list listened to the whole AudioController even where there is no
//    podcast position to read back: a pause, a buffering, a shuffle, a sleep
//    rebuilt every row and decoded up to 300 saved positions for nothing,
//    since each row already listens to nowPlaying on its own.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
// ignore: depend_on_referenced_packages
import 'package:file/file.dart' show File;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/perf_profile.dart' show tvUi;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_downloads.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/audio_collection_screen.dart';
import 'package:pileus/features/audio/presentation/audio_widgets.dart';
import 'package:pileus/features/audio/presentation/episode.dart';
import 'package:pileus/features/audio/presentation/track_tile.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

CatalogItem _album() => CatalogItem(
        id: 'MPRE1',
        title: 'Un album',
        mediaType: 'music',
        isDir: true,
        posterUrl: 'https://x/album.png',
        extra: const [
          MapEntry('kind', 'album'),
          MapEntry('plot', 'Artista 1'),
        ]);

CatalogItem _podcast() => CatalogItem(
    id: 'SH1',
    title: 'Un podcast',
    mediaType: 'podcast',
    isDir: true,
    posterUrl: 'https://x/podcast.png');

/// A show whose cover is not the default tint: its fade really runs.
CatalogItem _fading() => CatalogItem(
    id: 'SH2',
    title: 'Un podcast',
    mediaType: 'podcast',
    isDir: true,
    posterUrl: 'https://x/fade.png');

CatalogItem _song(int i) => CatalogItem(
        id: 's$i',
        title: 'Canzone numero $i',
        mediaType: 'music',
        extra: const [
          MapEntry('kind', 'song'),
          MapEntry('artist', 'Artista 1'),
          MapEntry('duration', '200'),
        ]);

CatalogItem _episode(int i) => CatalogItem(
        id: 'e$i',
        title: 'Episodio numero $i',
        mediaType: 'podcast',
        extra: const [
          MapEntry('kind', 'episode'),
          MapEntry('duration', '200'),
        ]);

/// The server side, all fake: no request leaves the test.
class _Repo extends Fake implements MediaRepository {
  /// Set before mounting: a show lists episodes, an album its songs.
  bool episodes = false;

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse(items: [
        for (var i = 0; i < 12; i++)
          if (episodes) _episode(i) else _song(i)
      ]);

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(
          item: CatalogItem(
              id: mediaId,
              title: 'Un podcast',
              mediaType: 'podcast',
              posterUrl: 'https://x/podcast.png',
              extra: const [MapEntry('plot', 'Di cosa parla questo show')]));
}

/// The bytes every image is served from, whatever the URL.
class _FakeFile implements File {
  _FakeFile(this.bytes);
  final Uint8List bytes;

  @override
  Future<Uint8List> readAsBytes() async => bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Keeps the real DefaultCacheManager -- and path_provider -- out of the test.
class _FakeCacheManager extends BaseCacheManager {
  _FakeCacheManager(this.bytes);
  final Uint8List bytes;
  int calls = 0;

  @override
  Stream<FileResponse> getFileStream(String url,
      {String? key, Map<String, String>? headers, bool withProgress = false}) {
    calls++;
    return Stream.value(FileInfo(_FakeFile(bytes), FileSource.Cache,
        DateTime.now().add(const Duration(days: 1)), url));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Future<Uint8List> _png(WidgetTester tester, Color c) async {
  final data = await tester.runAsync(() async {
    final rec = ui.PictureRecorder();
    Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 96, 96), Paint()..color = c);
    final image = await rec.endRecording().toImage(96, 96);
    return image.toByteData(format: ui.ImageByteFormat.png);
  });
  return data!.buffer.asUint8List();
}

/// What the podcast rows say is left to listen to.
List<String> _left(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(
        of: find.byType(EpisodeTile), matching: find.textContaining('Restano')))
    .map((t) => t.data ?? '')
    .toList();

/// How many elements of each kind were rebuilt, bucketed by widget type.
class _Rebuilds {
  final counts = <Type, int>{};
  bool _on = false;

  void install() {
    _on = true;
    debugOnRebuildDirtyWidget = (e, builtOnce) {
      if (!_on) return;
      final t = e.widget.runtimeType;
      counts[t] = (counts[t] ?? 0) + 1;
    };
  }

  void clear() => counts.clear();

  void stop() {
    _on = false;
    debugOnRebuildDirtyWidget = null;
  }

  int of(Type t) => counts[t] ?? 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final c = AudioController.instance;
  final ad = AudioDownloads.instance;
  final playlists = AudioPlaylists.instance;
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    repo = _Repo();
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'anna'))
      ..registerSingleton<MediaRepository>(repo);
    tvUi = false;
    ad.resetForTest();
    playlists.resetForTest();
    c.queue.clear();
    // Sync what the rows listen to, so that a bare notifyListeners() below is
    // really "the same state told again" and not a track change.
    c.notifyListeners();
  });

  tearDown(() async {
    tvUi = false;
    ad.resetForTest();
    c.queue.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await getIt.reset();
  });

  /// Serves every cover from [bytes]: assigning the static keeps the real
  /// DefaultCacheManager -- and path_provider -- out of the test.
  Future<void> serveCovers(WidgetTester tester, Color c) async {
    CachedNetworkImageProvider.defaultCacheManager =
        _FakeCacheManager(await _png(tester, c));
  }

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
    // The list arrives from the repository and the about text from a second
    // call: both need frames to land.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets("un album: un evento dell'audio non ricostruisce le righe",
      (tester) async {
    await serveCovers(tester, const Color(0xFFE01010));
    await show(tester, AudioCollectionScreen(pluginId: 'yt', item: _album()));
    expect(find.byType(TrackTile), findsWidgets);

    final r = _Rebuilds()..install();
    addTearDown(r.stop);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    r.clear();
    for (var i = 0; i < 10; i++) {
      // A pause, a buffering, a shuffle, a sleep: every controller event.
      c.notifyListeners();
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Each row already listens to nowPlaying: the list itself has no reason to
    // be rebuilt, and for an album there is no position to re-read either.
    expect(r.of(TrackTile), 0, reason: 'le righe si ricostruiscono per evento');
    expect(r.of(SliverList), 0, reason: 'la lista si ricostruisce per evento');
  });

  // A podcast is the one case where the list does listen to the controller:
  // its rows carry the episode's progress, which moves with playback. Narrowing
  // the list for albums must not take that away.
  testWidgets('un podcast: la posizione salvata arriva ancora alle righe',
      (tester) async {
    await serveCovers(tester, const Color(0xFFE01010));
    repo.episodes = true;
    final episode = AudioTrack.fromItem('pod', _episode(0));
    AudioHistory.savePosition(
        episode, const Duration(seconds: 30), const Duration(seconds: 200));
    await show(
        tester, AudioCollectionScreen(pluginId: 'pod', item: _podcast()));
    expect(find.byType(EpisodeTile), findsWidgets);
    final before = _left(tester);
    expect(before, isNotEmpty,
        reason: 'la riga dell\'episodio non mostra quanto resta');

    // A pause: where it stopped is saved, and the controller says so.
    AudioHistory.savePosition(
        episode, const Duration(seconds: 90), const Duration(seconds: 200));
    c.notifyListeners();
    await tester.pump(const Duration(milliseconds: 16));
    expect(_left(tester), isNot(before),
        reason: 'la posizione salvata non arriva più alle righe');
  });

  testWidgets('la sfumatura del tint non ricostruisce intestazione né righe',
      (tester) async {
    await serveCovers(tester, const Color(0xFFE01010));
    await show(tester, AudioCollectionScreen(pluginId: 'pod', item: _fading()));

    // The cover decodes on the real event loop. Small frames so the fade is
    // only just started when the measurement begins.
    final before =
        tester.widget<SliverAppBar>(find.byType(SliverAppBar)).backgroundColor;
    await tester.runAsync(() async {
      for (var i = 0; i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await tester.pump(const Duration(milliseconds: 1));
        if (tester
                .widget<SliverAppBar>(find.byType(SliverAppBar))
                .backgroundColor !=
            before) {
          break;
        }
      }
    });
    final after =
        tester.widget<SliverAppBar>(find.byType(SliverAppBar)).backgroundColor;
    expect(after, isNot(before),
        reason:
            'il tint non è mai arrivato: la sfumatura non è stata misurata');

    final r = _Rebuilds()..install();
    addTearDown(r.stop);
    // The rest of the 450 ms fade, one frame at a time.
    for (var i = 0; i < 28; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Only the app bar and the gradient depend on the tint.
    expect(r.of(TrackTile), 0, reason: 'le righe si ricostruiscono per frame');
    expect(r.of(SliverList), 0, reason: 'la lista si ricostruisce per frame');
    expect(r.of(SaveButton), 0,
        reason: "l'intestazione si ricostruisce per frame");
    expect(tester.takeException(), isNull);
  });
}
