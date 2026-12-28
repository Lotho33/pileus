// A held Up/Down on the TV series page: the remote's repeats (20 a second on
// Android boxes) went through 20 episodes in 1.2 s. Quick taps still all count.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  for (final cascade in [false, true]) {
    testWidgets('held: at most one episode every 110 ms (as presses: $cascade)',
        (tester) async {
      await open(tester);
      await tester.sendKeyDownEvent(down);
      await tester.pump(const Duration(milliseconds: 300));
      for (var t = 0; t < 1200; t += 50) {
        // Some boxes report a held key as presses one after the other.
        cascade
            ? await tester.sendKeyDownEvent(down)
            : await tester.sendKeyRepeatEvent(down);
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(at(), inInclusiveRange(8, 12));
      await tester.sendKeyUpEvent(down);
      await tester.pump(const Duration(seconds: 1));
      final stopped = at();
      await tester.pump(const Duration(seconds: 1));
      expect(at(), stopped);
    });
  }

  testWidgets('taps 40 ms apart all count, both ways', (tester) async {
    await open(tester);
    for (var i = 0; i < 10; i++) {
      await tester.sendKeyEvent(down);
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(at(), 11);
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(up);
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(at(), 7);
  });
}
