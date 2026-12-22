// Regression test for the double decode at native resolution: a
// CachedNetworkImage with memCacheWidth decodes a resized bitmap through
// octo_image's ResizeImage, then hands the *unwrapped* provider to
// imageBuilder — so an Image/DecorationImage built there resolves a second
// key, misses the ImageCache, reads the file again and decodes it at the
// image's native size. One fetch and one decode at the requested width, not
// two with a full-resolution copy on top.
import 'dart:async';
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
        CalendarEntry,
        CalendarRequest,
        CalendarResponse,
        CatalogItem,
        MediaGrpcClient;
import 'package:pileus/core/widgets/smart_logo.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/calendar_screen.dart';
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

/// Counts how many times the file was asked for: one count per resolve that
/// misses the ImageCache.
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

/// Answers getCalendar whenever the test says so.
class _CalendarClient implements MediaGrpcClient {
  final Completer<CalendarResponse> pending = Completer<CalendarResponse>();

  @override
  Future<CalendarResponse> getCalendar(CalendarRequest request) =>
      pending.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
    for (var i = 0; i < 40 && !done(); i++) {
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

/// The providers the calendar rows put inside a DecorationImage.
List<ImageProvider> _thumbProviders(WidgetTester tester) => tester
    .widgetList<DecoratedBox>(find.byType(DecoratedBox))
    .map((b) => b.decoration)
    .whereType<BoxDecoration>()
    .map((d) => d.image?.image)
    .whereType<ImageProvider>()
    .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() async => getIt.reset());

  testWidgets('SmartLogo shows one bitmap, decoded at the requested width',
      (tester) async {
    final bytes = await _png(tester, 1000, 400);
    final cacheManager = _FakeCacheManager(bytes);
    // SmartLogo builds its CachedNetworkImage without a cacheManager, so the
    // provider falls back to this static one. Assigning it here also keeps
    // the real DefaultCacheManager (and path_provider) out of the test.
    CachedNetworkImageProvider.defaultCacheManager = cacheManager;

    await tester.pumpWidget(const MediaQuery(
      data: MediaQueryData(devicePixelRatio: 1.0, size: Size(800, 600)),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: SmartLogo(
          // No meta: the 3:1 fallback, 300×100 logical at dpr 1 → a 300 px
          // decode, against a 1000 px source.
          url: 'https://x/logo.png',
          meta: null,
          maxWidth: 300,
          maxHeight: 100,
          fallback: SizedBox.shrink(),
        ),
      ),
    ));
    await settle(tester, () => _decodedWidths(tester).isNotEmpty);
    await tester.pump();

    // One read of the file, not one per provider.
    expect(cacheManager.calls, 1);
    // What Image was handed is the resized provider, so it shares the
    // ImageCache key octo_image already resolved.
    final providers =
        tester.widgetList<Image>(find.byType(Image)).map((w) => w.image);
    expect(providers, isNotEmpty);
    expect(providers.every((p) => p is ResizeImage), isTrue);
    // And the bitmap on screen is the 300 px one, not the 1000 px one.
    expect(_decodedWidths(tester), isNotEmpty);
    expect(_decodedWidths(tester), everyElement(300));
  });

  testWidgets('CalendarScreen thumbnail is decoded once', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final bytes = await _png(tester, 1000, 400);
    final cacheManager = _FakeCacheManager(bytes);
    CachedNetworkImageProvider.defaultCacheManager = cacheManager;

    final client = _CalendarClient();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    getIt.registerSingleton<MediaRepository>(
        MediaRepository(prefs, getIt<AuthInterceptor>()));

    await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
    await tester.pump();
    client.pending.complete(CalendarResponse(entries: [
      CalendarEntry(
        pluginId: 'p',
        releaseAt: '2026-12-22T00:00:00Z',
        allDay: true,
        item: CatalogItem(
            id: 'i', title: 'Un titolo', posterUrl: 'https://x/p.png'),
      ),
    ]));
    await settle(tester, () => _thumbProviders(tester).isNotEmpty);
    await tester.pump();

    expect(find.text('Un titolo'), findsOneWidget);
    expect(cacheManager.calls, 1);
    final thumbs = _thumbProviders(tester);
    expect(thumbs, isNotEmpty);
    expect(thumbs.every((p) => p is ResizeImage), isTrue);
  });
}
