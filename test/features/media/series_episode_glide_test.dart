// The TV series page's episodes slid by a row at once: the focused row stood
// still and the texts changed under it. They glide now, as the other lists.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart';
import 'package:pileus/core/motion.dart';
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
  const down = LogicalKeyboardKey.arrowDown, up = LogicalKeyboardKey.arrowUp;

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
                  episodeCount: 60)
            ],
            series: null)));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(at(), 1);
  }

  double y(WidgetTester tester, int n) =>
      tester.getTopLeft(find.text('Titolo $n')).dy;

  testWidgets('a press glides to the next row, and back', (tester) async {
    await open(tester);
    final row = y(tester, 2) - y(tester, 1), top = y(tester, 1);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(down);
      await tester.pump(const Duration(milliseconds: 300));
    }
    // Within the rows in view nothing moves; the next one still shows.
    expect(at(), 4);
    expect(y(tester, 1), top);
    await tester.sendKeyEvent(down);
    await tester.pump();
    final seen = <double>[];
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      seen.add(y(tester, 5));
    }
    expect(at(), 5);
    expect(seen.toSet().length, greaterThan(6), reason: 'in between: $seen');
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i], lessThanOrEqualTo(seen[i - 1]));
    }
    expect(seen.last, moreOrLessEquals(top + 3 * row, epsilon: .5));
    expect(find.text('2–6 / 60'), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(up);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(at(), 1);
    expect(y(tester, 1), moreOrLessEquals(top, epsilon: .5));
  });

  testWidgets('held, it never stops nor goes back on the way', (tester) async {
    await open(tester);
    final start = tester.binding.clock.now(), was = episodeClock;
    episodeClock = () => tester.binding.clock.now().difference(start);
    addTearDown(() => episodeClock = was);
    await tester.sendKeyDownEvent(down);
    await tester.pump(const Duration(milliseconds: 400));
    double at0() => tester
        .state<ScrollableState>(find
            .ancestor(
                of: find.text('Titolo ${at()}'),
                matching: find.byType(Scrollable))
            .first)
        .position
        .pixels;
    final seen = <double>[];
    for (var t = 0; t < 1500; t += 10) {
      if (t % 50 == 0) await tester.sendKeyRepeatEvent(down);
      await tester.pump(const Duration(milliseconds: 10));
      if (t > 700) seen.add(at0());
    }
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i], greaterThan(seen[i - 1]), reason: '$i');
    }
    await tester.sendKeyUpEvent(down);
    await tester.pump(const Duration(seconds: 1));
    // The focused one is in view.
    expect(find.text('Titolo ${at()}').hitTestable(), findsOneWidget);
  });

  testWidgets('no animations: there at once', (tester) async {
    uiAnimations = false;
    addTearDown(() => uiAnimations = true);
    await open(tester);
    final top = y(tester, 1), row = y(tester, 2) - top;
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(down);
      await tester.pump();
    }
    await tester.pump();
    expect(at(), 5);
    expect(y(tester, 5), moreOrLessEquals(top + 3 * row, epsilon: .5));
  });
}
