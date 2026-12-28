// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_details_screen.dart';
import 'package:pileus/features/downloads/bloc/download_options_cubit.dart'
    show DownloadBatchCandidate, DownloadBatchGroup;
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';

/// A long season (anime / long-running series): the shape where the grid's
/// per-card download groups are expensive. The grid is
/// `GridView.builder(shrinkWrap: true, physics: NeverScrollableScrollPhysics())`
/// nested in the page's CustomScrollView, so it builds every shown card in one
/// pass — no viewport culls it.
const _kSeasonSize = 240;

final _episodes = [
  for (var i = 1; i <= _kSeasonSize; i++)
    EpisodeInfo(
      id: 'ep-$i',
      title: 'Episodio $i',
      episodeNumber: i,
      seasonNumber: 1,
      thumbnailUrl: 'poster-$i',
    ),
];

final _seriesDetails = DetailsResponse(
  item: CatalogItem(id: 'show', title: 'Serie', mediaType: 'series'),
  series: SeriesDetails(seasons: [
    SeasonInfo(
        number: 1,
        label: 'Stagione 1',
        directoryId: 's1',
        episodeCount: _kSeasonSize),
  ]),
);

class _LongSeasonRepo extends MediaRepository {
  _LongSeasonRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      _seriesDetails;

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      parentId == 's1' ? BrowseResponse(episodes: _episodes) : BrowseResponse();

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];
}

/// `_EpisodeCard` is private, so `find.byType` cannot see it: count the
/// instances by runtimeType string instead.
List<dynamic> _cards(WidgetTester tester) => tester
    .widgetList(find
        .byWidgetPredicate((w) => w.runtimeType.toString() == '_EpisodeCard'))
    .toList();

List<DownloadBatchGroup> _groupsOf(dynamic card) =>
    (card as dynamic).batchGroups as List<DownloadBatchGroup>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'la lista dei candidati della stagione è costruita una volta per '
      'rebuild e non una per card', (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await getIt.reset();
    final repo = _LongSeasonRepo(await SharedPreferences.getInstance());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerSingleton(
        StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
    addTearDown(getIt.reset);

    await tester.pumpWidget(const MaterialApp(
      home: DesktopDetailsScreen(pluginId: 'p', mediaId: 'show'),
    ));
    // Details land, then the seasons grid's Browse for S1.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Episodi'), findsOneWidget);

    // Scroll the page toward the bottom until the lazy window shows the whole
    // season (_maybeGrow adds _pageSize = 24 per frame).
    final pos = Scrollable.of(tester.element(find.text('Episodi'))).position;
    for (var i = 0; i < 60 && _cards(tester).length < _kSeasonSize; i++) {
      if (pos.hasContentDimensions) pos.jumpTo(pos.maxScrollExtent);
      await tester.pump(const Duration(milliseconds: 16));
    }

    final cards = _cards(tester);
    expect(cards.length, _kSeasonSize,
        reason:
            'la griglia shrinkWrap non culla: costruisce tutte le mostrate');

    // How much work the rebuild did for the cards' download groups: distinct
    // objects (identity), so a list rebuilt per card is counted per copy.
    final seasonLists = <List<DownloadBatchCandidate>>{};
    final distinctCandidates = <DownloadBatchCandidate>{};
    for (final card in cards) {
      for (final g in _groupsOf(card)) {
        distinctCandidates.addAll(g.candidates);
        if (g.candidates.length == _kSeasonSize) seasonLists.add(g.candidates);
      }
    }

    // «Scarica la stagione» is the same list for every card: one build per
    // rebuild, not one per card (240 lists × 240 candidati = 57.600 objects
    // per rebuild before the fix).
    expect(seasonLists.length, 1);
    // Only the per-card «prossimi N episodi» lists may still vary: 240 + 1189.
    expect(distinctCandidates.length, lessThanOrEqualTo(1500));

    // The picker itself is unchanged: whole season + next 5 from this card.
    final byIndex = {for (final c in cards) (c as dynamic).index as int: c};
    final first = _groupsOf(byIndex[0]!);
    expect(first.first.label, 'Scarica la stagione ($_kSeasonSize episodi)');
    expect(first.first.candidates.length, _kSeasonSize);
    expect(first.first.candidates.first.mediaId, 'ep-1');
    expect(first.last.label, 'Scarica i prossimi 5 episodi');
    expect(first.last.candidates.length, 5);
    expect(first.last.candidates.map((c) => c.mediaId).toList(),
        ['ep-1', 'ep-2', 'ep-3', 'ep-4', 'ep-5']);

    final mid = _groupsOf(byIndex[237]!);
    expect(mid.last.label, 'Scarica i prossimi 3 episodi');
    expect(mid.last.candidates.map((c) => c.mediaId).toList(),
        ['ep-238', 'ep-239', 'ep-240']);

    // Last episode: nothing left after it, so only the season group.
    final last = _groupsOf(byIndex[_kSeasonSize - 1]!);
    expect(last.length, 1);
    expect(last.single.label, 'Scarica la stagione ($_kSeasonSize episodi)');

    await tester.pump(const Duration(seconds: 5));
  });
}
