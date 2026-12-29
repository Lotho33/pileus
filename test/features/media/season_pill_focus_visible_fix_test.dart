// ↑ from the episodes goes to the pill of the season being shown, which looked
// the same with the focus and without (Android TV emulator, 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart';
import 'package:pileus/core/theme/app_theme.dart';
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
        for (var i = 1; i <= 60; i++)
          EpisodeInfo(
              id: 'e$i', title: 'Titolo $i', episodeNumber: i, seasonNumber: 1),
      ]);
}

void main() {
  const up = LogicalKeyboardKey.arrowUp;

  // The episode with the focus.
  int at() {
    var n = 0;
    void look(Element e) {
      if (e.widget case Text(:final data?)) {
        final m = RegExp(r'Titolo (\d+)').firstMatch(data);
        if (m != null) n = int.parse(m[1]!);
      }
      e.visitChildren(look);
    }

    look(FocusManager.instance.primaryFocus!.context! as Element);
    return n;
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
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
            item: CatalogItem(id: 'show', title: 'Serie', mediaType: 'series'),
            seasons: [
              SeasonInfo(
                  number: 1,
                  label: 'Stagione 1',
                  directoryId: 's1',
                  episodeCount: 60),
              SeasonInfo(
                  number: 2,
                  label: 'Stagione 2',
                  directoryId: 's2',
                  episodeCount: 60)
            ],
            series: null)));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(at(), 1);
  }

  testWidgets('the season shown: its pill tells the focus', (tester) async {
    await open(tester);
    BoxDecoration pill() => tester
        .widget<AnimatedContainer>(find
            .ancestor(
                of: find.text('Stagione 1').last,
                matching: find.byType(AnimatedContainer))
            .first)
        .decoration! as BoxDecoration;
    final before = pill();
    await tester.sendKeyEvent(up);
    await tester.pump(const Duration(milliseconds: 300));
    expect(pill().border, isNot(before.border));
  });

  testWidgets('the pills have the font of the app', (tester) async {
    await open(tester);
    final style = tester
        .widget<RichText>(find.descendant(
            of: find.text('Stagione 2'), matching: find.byType(RichText)))
        .text
        .style!;
    expect(style.fontFamily, AppTheme.bodyFont);
  });
}
