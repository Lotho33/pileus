// Regression test for the hero re-fetching its full-screen fanart on every
// D-pad step. plugin_page's _onItemFocused writes the focused item into the
// hero's ValueNotifier with no throttle, and the shell's ValueListenableBuilder
// rebuilds HomeHeroBackground on every change: a sweep across a 20-card row
// started ~20 backdropSrc(..., proxy: true) requests — each one a server-side
// resize through mycelium's /img plus a full-screen decode — in a couple of
// seconds. The hero now swaps its image only once the focus has been still for
// the debounce window; the metadata layers are built by the shell and stay
// immediate.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
// ignore: depend_on_referenced_packages
import 'package:file/file.dart' show File;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show CatalogItem;
import 'package:pileus/core/perf_profile.dart' show lowPowerUi, tvUi;
import 'package:pileus/features/media/presentation/widgets/home_hero_background.dart';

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

/// Records every URL the hero asked the cache for: one entry per fetch that
/// missed the ImageCache, i.e. one download (and, on a TV, one /img resize).
class _FakeCacheManager extends BaseCacheManager {
  _FakeCacheManager(this.bytes);
  final Uint8List bytes;
  final List<String> urls = [];

  @override
  Stream<FileResponse> getFileStream(String url,
      {String? key, Map<String, String>? headers, bool withProgress = false}) {
    urls.add(url);
    return Stream.value(FileInfo(_FakeFile(bytes), FileSource.Cache,
        DateTime.now().add(const Duration(days: 1)), url));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

String _url(int n) => 'https://cdn.example/fanart$n.jpg';

CatalogItem _item(int n) => CatalogItem(
      id: 'i$n',
      title: 'Titolo $n',
      extra: {'fanart_url': _url(n)}.entries,
    );

Widget _hero(CatalogItem item) => MediaQuery(
      data: const MediaQueryData(devicePixelRatio: 1.0, size: Size(1280, 720)),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: HomeHeroBackground(item: item),
      ),
    );

/// The upstream URLs the hero currently hands to CachedNetworkImage (both
/// crossfade layers — an empty layer builds no image at all).
List<String> _heroImageUrls(WidgetTester tester) => tester
    .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
    .map((w) => w.imageUrl)
    .toList();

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
/// real delays for a fetch to land. The fake clock does not advance, so a
/// pending debounce timer stays pending here.
Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await tester.pump();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    lowPowerUi = false;
    tvUi = false;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  testWidgets('a D-pad sweep downloads one fanart, not one per card',
      (tester) async {
    final cache = _FakeCacheManager(await _png(tester, 64, 36));
    // The hero builds its CachedNetworkImage without a cacheManager, so the
    // provider falls back to this static one (also keeps path_provider out).
    CachedNetworkImageProvider.defaultCacheManager = cache;

    await tester.pumpWidget(_hero(_item(1)));
    await settle(tester);
    expect(cache.urls, [_url(1)]);

    // Holding D-pad Right: the focus lands on a new card every frame and no
    // time passes in between.
    for (var n = 2; n <= 21; n++) {
      await tester.pumpWidget(_hero(_item(n)));
    }
    await settle(tester);
    // The cards crossed while the focus was moving cost nothing.
    expect(cache.urls, [_url(1)]);

    // Once the focus stops, only the resting card's fanart is fetched.
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    expect(cache.urls, [_url(1), _url(21)]);
  });

  testWidgets('the hero image follows the resting card, not every card',
      (tester) async {
    CachedNetworkImageProvider.defaultCacheManager =
        _FakeCacheManager(await _png(tester, 64, 36));

    await tester.pumpWidget(_hero(_item(1)));
    await tester.pump();
    expect(_heroImageUrls(tester), [_url(1)]);

    await tester.pumpWidget(_hero(_item(2)));
    await tester.pump();
    // Still the previous fanart while the focus is moving.
    expect(_heroImageUrls(tester), everyElement(_url(1)));

    await tester.pump(const Duration(milliseconds: 300));
    expect(_heroImageUrls(tester), contains(_url(2)));
  });
}
