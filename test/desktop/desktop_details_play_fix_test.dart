import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_details_screen.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';

/// A series whose season Browse never answers: server unreachable, timeout,
/// locked profile — anything that makes `browse()` throw.
class _BrokenBrowseRepo extends MediaRepository {
  _BrokenBrowseRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  int browseCalls = 0;

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      _seriesDetails;

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) {
    browseCalls++;
    throw Exception('server unreachable');
  }

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];
}

final _seriesDetails = DetailsResponse(
  item: CatalogItem(id: 'show', title: 'Serie', mediaType: 'series'),
  series: SeriesDetails(seasons: [
    SeasonInfo(
        number: 1, label: 'Stagione 1', directoryId: 's1', episodeCount: 3),
  ]),
);

Future<_BrokenBrowseRepo> _pumpDetails(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await getIt.reset();
  final repo = _BrokenBrowseRepo(await SharedPreferences.getInstance());
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  await tester.pumpWidget(const MaterialApp(
    home: DesktopDetailsScreen(pluginId: 'p', mediaId: 'show'),
  ));
  // Details land, then the seasons row's own (already guarded) browse fails.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return repo;
}

Finder get _playButton =>
    find.widgetWithText(FilledButton, 'Riproduci 1ª puntata');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'a series Play whose browse() fails says so instead of '
      'staying silent', (tester) async {
    final repo = await _pumpDetails(tester);
    expect(_playButton, findsOneWidget);

    final escaped = <Object>[];
    final before = repo.browseCalls;
    await runZonedGuarded(() async {
      tester.widget<FilledButton>(_playButton).onPressed!.call();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }, (e, _) => escaped.add(e));

    // The failure used to escape _play's Future as an uncaught async error.
    expect(escaped, isEmpty);
    expect(repo.browseCalls, before + 1);
    expect(find.textContaining('Impossibile caricare gli episodi'),
        findsOneWidget);
    expect(find.textContaining('server unreachable'), findsOneWidget);
    // Still on the details page, button intact.
    expect(find.text('Serie'), findsWidgets);
    expect(tester.widget<FilledButton>(_playButton).enabled, isTrue);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'Play works again after a failed season load — no stuck '
      'loading state', (tester) async {
    final repo = await _pumpDetails(tester);

    final escaped = <Object>[];
    await runZonedGuarded(() async {
      tester.widget<FilledButton>(_playButton).onPressed!.call();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }, (e, _) => escaped.add(e));
    expect(escaped, isEmpty);
    expect(find.textContaining('Impossibile caricare gli episodi'),
        findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    final before = repo.browseCalls;
    expect(tester.widget<FilledButton>(_playButton).enabled, isTrue);
    tester.widget<FilledButton>(_playButton).onPressed!.call();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(repo.browseCalls, before + 1);
    expect(find.textContaining('Impossibile caricare gli episodi'),
        findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
  });
}
