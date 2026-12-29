// The TV series page at the usual 540 logical pixels: the bottom of «g» and
// «p» was cut off in the episodes' titles and plots (Android TV emulator,
// 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/widgets/series_page_layout.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRepo extends MediaRepository {
  _FakeRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse(episodes: [
        for (var i = 1; i <= 10; i++)
          EpisodeInfo(
              id: 'e$i',
              title: 'Titolo $i',
              plot: 'Trama $i',
              duration: 50,
              episodeNumber: i,
              seasonNumber: 1),
      ]);
}

void main() {
  for (final dpr in [2.0, 1.0]) {
    testWidgets('episode lines have their whole height, density $dpr',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = dpr;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      await getIt.reset();
      addTearDown(getIt.reset);
      getIt.registerSingleton<MediaRepository>(
          _FakeRepo(await SharedPreferences.getInstance()));
      getIt.registerSingleton(
          StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
      await tester.pumpWidget(MaterialApp(
          home: SeriesLayout(
              pluginId: 'p',
              item:
                  CatalogItem(id: 'show', title: 'Serie', mediaType: 'series'),
              seasons: [
                for (var n = 1; n <= 2; n++)
                  SeasonInfo(
                      number: n,
                      label: 'Stagione $n',
                      directoryId: 's$n',
                      episodeCount: 10)
              ],
              series: null)));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      for (final line in ['Titolo 1', 'Trama 1']) {
        final p = tester.renderObject<RenderParagraph>(find
            .descendant(
                of: find.textContaining(line, findRichText: true).first,
                matching: find.byType(RichText),
                matchRoot: true)
            .first);
        expect(p.size.height,
            greaterThanOrEqualTo(p.getMaxIntrinsicHeight(p.size.width) - .01),
            reason: line);
        // DM Sans: 1.3 of line for a descender of .21; under 1.1 it is cut.
        expect(p.text.style!.height, greaterThanOrEqualTo(1.1), reason: line);
      }
    });
  }
}
