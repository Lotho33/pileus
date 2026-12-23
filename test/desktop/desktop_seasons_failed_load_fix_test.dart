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

/// Two seasons, both full. Season 1's Browse fails once — a transient server
/// blip (timeout, locked profile, plugin unreachable for a moment) — and
/// answers normally from then on. Season 2 always answers.
class _FlakyBrowseRepo extends MediaRepository {
  _FlakyBrowseRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  final Map<String, int> browseCalls = {};

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      _seriesDetails;

  @override
  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    browseCalls[parentId] = (browseCalls[parentId] ?? 0) + 1;
    if (parentId == 's1' && browseCalls[parentId] == 1) {
      throw Exception('server unreachable');
    }
    return BrowseResponse(episodes: [
      EpisodeInfo(
          id: '$parentId-e1',
          title: '${parentId.toUpperCase()}E1',
          episodeNumber: 1,
          seasonNumber: parentId == 's1' ? 1 : 2,
          parentId: parentId),
    ]);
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
        number: 1, label: 'Stagione 1', directoryId: 's1', episodeCount: 1),
    SeasonInfo(
        number: 2, label: 'Stagione 2', directoryId: 's2', episodeCount: 1),
  ]),
);

Future<_FlakyBrowseRepo> _pumpDetails(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await getIt.reset();
  final repo = _FlakyBrowseRepo(await SharedPreferences.getInstance());
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  await tester.pumpWidget(const MaterialApp(
    home: DesktopDetailsScreen(pluginId: 'p', mediaId: 'show'),
  ));
  // Details land, then the seasons grid's own browse for S1 fails.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return repo;
}

Finder chip(String label) => find.widgetWithText(ChoiceChip, label);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'una stagione il cui primo Browse fallisce offre "Riprova" invece di '
      '"Nessun episodio." definitivo', (tester) async {
    final repo = await _pumpDetails(tester);
    expect(repo.browseCalls['s1'], 1);

    expect(find.text('Stagione non caricata.'), findsOneWidget);
    expect(find.text('Nessun episodio.'), findsNothing);
    final retry = find.widgetWithText(TextButton, 'Riprova');
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // The retry really re-issues the Browse and the episodes come back.
    expect(repo.browseCalls['s1'], 2);
    expect(find.textContaining('S1E1'), findsOneWidget);
    expect(find.text('Nessun episodio.'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'tornando a una stagione il cui primo Browse era fallito la '
      'richiesta viene rifatta', (tester) async {
    final repo = await _pumpDetails(tester);

    await tester.tap(chip('Stagione 2'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('S2E1'), findsOneWidget);

    await tester.tap(chip('Stagione 1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // The failed season must not be served from a cached empty list: the
    // Browse is issued again and the episodes show up.
    expect(repo.browseCalls['s1'], 2);
    expect(find.textContaining('S1E1'), findsOneWidget);
    expect(find.text('Nessun episodio.'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
  });
}
