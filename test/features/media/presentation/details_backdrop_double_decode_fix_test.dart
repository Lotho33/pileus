// Regression test for the double decode behind the TV details backdrops.
//
// A CachedNetworkImage with memCacheWidth decodes a resized bitmap through
// octo_image's ResizeImage, then hands the *unwrapped* provider to
// imageBuilder: the Image built there resolves a second ImageCache key,
// misses, reads the file again and decodes it at the source's native size.
// Every full-screen backdrop (series, movie, anime movie) had that shape.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
// ignore: depend_on_referenced_packages
import 'package:file/file.dart' show File;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        BrowseResponse,
        CatalogItem,
        DetailsResponse,
        MediaGrpcClient,
        MovieDetails,
        SeasonInfo,
        SeriesDetails,
        StreamsResponse;
import 'package:pileus/core/perf_profile.dart' show tvUi;
import 'package:pileus/features/media/bloc/details_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/details_screen.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

/// Counts how many times the file was asked for, per URL: one count per
/// resolve that misses the ImageCache.
class _FakeCacheManager extends BaseCacheManager {
  _FakeCacheManager(this.bytes);
  final Uint8List bytes;
  final Map<String, int> callsByURL = {};

  int callsFor(String url) => callsByURL[url] ?? 0;

  @override
  Stream<FileResponse> getFileStream(String url,
      {String? key, Map<String, String>? headers, bool withProgress = false}) {
    callsByURL[url] = (callsByURL[url] ?? 0) + 1;
    return Stream.value(FileInfo(_FakeFile(bytes), FileSource.Cache,
        DateTime.now().add(const Duration(days: 1)), url));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Answers getDetails with a fixed response; every other call is empty.
class _BackdropRepo extends MediaRepository {
  _BackdropRepo(SharedPreferences prefs, this.response)
      : super(prefs, AuthInterceptor());
  final DetailsResponse response;

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      response;

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse();

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse();

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];
}

class _UnusedGrpcClient implements MediaGrpcClient {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Future<Uint8List> _png(WidgetTester tester, int width, int height) async {
  final data = await tester.runAsync(() async {
    final rec = ui.PictureRecorder();
    Canvas(rec).drawRect(
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..color = const Color(0xFF101010));
    final image = await rec.endRecording().toImage(width, height);
    return image.toByteData(format: ui.ImageByteFormat.png);
  });
  return data!.buffer.asUint8List();
}

/// The decoder runs on the real event loop, so frames have to be paced with
/// real delays for a decode to land.
Future<void> settle(WidgetTester tester, bool Function() done) async {
  await tester.runAsync(() async {
    for (var i = 0; i < 60 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await tester.pump();
    }
  });
}

/// The widths of the bitmaps really decoded and painted.
List<int> _decodedWidths(WidgetTester tester) => [
      for (final element in find.byType(RawImage).evaluate())
        if ((element.renderObject as RenderImage).image != null)
          (element.renderObject as RenderImage).image!.width,
    ];

Future<void> _pumpDetails(WidgetTester tester, DetailsResponse response) async {
  // 1920×1080 at dpr 1.0 on a TV interface: backdropCacheWidth clamps to
  // 1280, while the source PNG is 2000×1125.
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();

  await getIt.reset();
  final repo = _BackdropRepo(prefs, response);
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerSingleton<MediaRepository>(repo);
  getIt.registerSingleton<MediaGrpcClient>(_UnusedGrpcClient());
  getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
  getIt.registerSingleton<DetailsBloc>(DetailsBloc(repo));
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  await tester.pumpWidget(
      const MaterialApp(home: DetailsScreen(pluginId: 'p', mediaId: 'm')));
  // Details land, the bloc emits, AnimatedSwitcher swaps in the layout.
  await settle(tester, () => _decodedWidths(tester).isNotEmpty);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    tvUi = true;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() => tvUi = false);

  testWidgets('the series backdrop is read and decoded once, at 1280 px',
      (tester) async {
    const url = 'https://x/backdrop.png';
    final bytes = await _png(tester, 2000, 1125);
    final cacheManager = _FakeCacheManager(bytes);
    CachedNetworkImageProvider.defaultCacheManager = cacheManager;

    await _pumpDetails(
        tester,
        DetailsResponse(
          item: CatalogItem(
              id: 'show', title: 'Serie', mediaType: 'series', isDir: true),
          series: SeriesDetails(fanartUrl: url, seasons: [
            SeasonInfo(number: 1, label: 'Stagione 1', directoryId: 's1'),
          ]),
        ));

    // The bitmap on screen is the 1280 px one, not the 2000 px source.
    expect(_decodedWidths(tester), isNotEmpty);
    expect(_decodedWidths(tester), everyElement(1280));
    // And one read of the file, not one per provider.
    expect(cacheManager.callsFor(url), 1);

    // DetailsBloc records a metric whose debounced save is a 2 s Timer: let it
    // fire, or the pending-timer invariant fails at teardown.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('the movie backdrop is read and decoded once, at 1280 px',
      (tester) async {
    const url = 'https://x/backdrop.png';
    final bytes = await _png(tester, 2000, 1125);
    final cacheManager = _FakeCacheManager(bytes);
    CachedNetworkImageProvider.defaultCacheManager = cacheManager;

    await _pumpDetails(
        tester,
        DetailsResponse(
          item: CatalogItem(id: 'm', title: 'Film', mediaType: 'movie'),
          movie: MovieDetails(fanartUrl: url),
        ));

    // The bitmap on screen is the 1280 px one, not the 2000 px source.
    expect(_decodedWidths(tester), isNotEmpty);
    expect(_decodedWidths(tester), everyElement(1280));
    // And one read of the file, not one per provider.
    expect(cacheManager.callsFor(url), 1);

    // DetailsBloc records a metric whose debounced save is a 2 s Timer: let it
    // fire, or the pending-timer invariant fails at teardown.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('the anime movie backdrop is read and decoded once, at 1280 px',
      (tester) async {
    const url = 'https://x/backdrop.png';
    final bytes = await _png(tester, 2000, 1125);
    final cacheManager = _FakeCacheManager(bytes);
    CachedNetworkImageProvider.defaultCacheManager = cacheManager;

    await _pumpDetails(
        tester,
        DetailsResponse(
          item: CatalogItem(
              id: 'a',
              title: 'Anime',
              mediaType: 'movie',
              extra: {'anilist_id': '1'}.entries),
          movie: MovieDetails(fanartUrl: url),
        ));

    // The bitmap on screen is the 1280 px one, not the 2000 px source.
    expect(_decodedWidths(tester), isNotEmpty);
    expect(_decodedWidths(tester), everyElement(1280));
    // And one read of the file, not one per provider.
    expect(cacheManager.callsFor(url), 1);

    // DetailsBloc records a metric whose debounced save is a 2 s Timer: let it
    // fire, or the pending-timer invariant fails at teardown.
    await tester.pump(const Duration(seconds: 3));
  });
}
