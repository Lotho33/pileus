// Regression: on a TV, one ←/→ step inside the search results rebuilt every
// card in the visible window instead of just moving the highlight.
//
// _SearchCarouselState._onItemFocused called setState to refresh the info
// panel under the row; that reran the whole _SearchCarousel build(), i.e. a
// fresh CardCarouselBlock holding a freshly mapped item list, so
// _FixedCarouselViewState.didUpdateWidget ran and threw its BuiltCards memo
// away — the windowed rendering that otherwise builds one card per step was
// defeated by the host. The home screen already avoids exactly this
// (plugin_page.dart: "No setState: only the hero/metadata
// ValueListenableBuilder reacts").
//
// The steps below move focus through the cards' own FocusNodes rather than
// through key events: that is the same call the row makes on a ←/→
// (_PosterCardView.onFocused → _onCardFocused → interaction.onItemFocused),
// without RowHoldPacer throttling a run of presses in test time.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogItem, SearchFiltersResponse, SearchResponse;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/search_screen.dart';
import 'package:pileus/features/media/presentation/widgets/quick_search_area.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';

/// A search answering with more results than fit in the row at once, so the
/// carousel's windowing (and its memo) has something to window. No posterUrl:
/// the card draws its title instead of reaching the network.
class _FakeRepo implements MediaRepository {
  @override
  Future<SearchResponse> search(String pluginId, String query,
          {int page = 1, Map<String, String> filters = const {}}) async =>
      SearchResponse(
        items: [
          for (var i = 0; i < 12; i++)
            CatalogItem(id: 'm$i', title: 'Film $i', posterUrl: ''),
        ],
        hasMore: false,
      );

  @override
  Future<SearchFiltersResponse> getSearchFilters(String pluginId) async =>
      SearchFiltersResponse(filters: []);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(RowHoldPacer.reset);
  tearDown(() async => getIt.reset());

  /// The poster cards the row built so far, by the key the row gives them
  /// ('<pluginId>_<itemId>_<index>'): [prefix] tells the two hosts apart.
  Map<String, Widget> cards(WidgetTester tester, String prefix) => {
        for (final w
            in tester.widgetList<RepaintBoundary>(find.byType(RepaintBoundary)))
          if (w.key case final ValueKey<String> k?
              when k.value.startsWith(prefix))
            k.value: w,
      };

  /// The cards built anew between two readings: same key, new widget.
  List<String> rebuilt(Map<String, Widget> before, Map<String, Widget> after) =>
      [
        for (final e in after.entries)
          if (!identical(before[e.key], e.value)) e.key,
      ];

  // A title is drawn twice while it is the focused one: the card's own and
  // the info panel's under the row.
  int titles(WidgetTester tester, String t) => find.text(t).evaluate().length;

  Future<void> openResults(WidgetTester tester) async {
    getIt.registerSingleton<MediaRepository>(_FakeRepo());
    getIt.registerFactory<DiscoveryBloc>(
        () => DiscoveryBloc(getIt<MediaRepository>()));
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(
      home: SearchScreen(
          pluginId: 'pl', pluginName: 'Plugin', initialQuery: 'mat'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byKey(const ValueKey('pl_m0_0')), findsOneWidget);
  }

  // The card's own Focus is inside the RepaintBoundary the memo keys on.
  FocusNode cardFocus(WidgetTester tester, String prefix, int i) => tester
      .widgetList<Focus>(find.descendant(
          of: find.byKey(ValueKey('$prefix${i}_$i')),
          matching: find.byType(Focus)))
      .first
      .focusNode!;

  Future<void> focusCard(WidgetTester tester, String prefix, int i) async {
    cardFocus(tester, prefix, i).requestFocus();
    await tester.pumpAndSettle();
  }

  /// Opens the home's quick search and types «MAT» on the on-screen keyboard
  /// (350 ms debounce), so the preview row holds more results than its slots.
  Future<void> openQuickSearch(WidgetTester tester) async {
    getIt.registerSingleton<MediaRepository>(_FakeRepo());
    getIt.registerFactory<DiscoveryBloc>(
        () => DiscoveryBloc(getIt<MediaRepository>()));
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final barFocus = FocusNode();
    addTearDown(barFocus.dispose);
    final controller = QuickSearchController();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: QuickSearchArea(
              pluginId: 'qs',
              pluginName: 'Plugin',
              barFocusNode: barFocus,
              controller: controller,
              onDismiss: () {},
            ),
          ),
        ),
      ),
    ));
    controller.requestOpen(barFocus);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    for (final letter in ['M', 'A', 'T']) {
      await tester.tap(find.text(letter));
    }
    await tester.pump(const Duration(milliseconds: 400)); // debounce
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('qs_m0_0')), findsOneWidget);
  }

  testWidgets('TV: un passo del D-pad non ricostruisce la riga',
      (tester) async {
    await openResults(tester);
    await focusCard(tester, 'pl_m', 0);
    expect(titles(tester, 'Film 0'), 2, reason: 'card + pannello informativo');

    final before = cards(tester, 'pl_m');
    expect(before, isNotEmpty);

    // One step right: the window does not move (7 slots), so the row itself
    // has nothing to rebuild — only the info panel should react.
    await focusCard(tester, 'pl_m', 1);

    expect(titles(tester, 'Film 1'), 2,
        reason: 'il pannello informativo deve seguire il focus');
    expect(rebuilt(before, cards(tester, 'pl_m')), isEmpty,
        reason: 'card ricostruite da un solo passo del D-pad');
  });

  testWidgets(
      'TV: quando la riga si muove, le card che entrano si costruiscono',
      (tester) async {
    await openResults(tester);
    await focusCard(tester, 'pl_m', 0);

    // Past the visible slots the window slides: the cards coming in must be
    // built (the memo is not one that never rebuilds anything).
    final before = cards(tester, 'pl_m');
    await focusCard(tester, 'pl_m', 8);
    final after = cards(tester, 'pl_m');
    expect(rebuilt(before, after), isNotEmpty,
        reason: 'la finestra si è mossa: qualcosa deve essere nuovo');
    // What stayed inside the window is the very same widget, memo included.
    for (final e in before.entries) {
      if (after[e.key] != null) {
        expect(identical(after[e.key], e.value), isTrue,
            reason: '${e.key} ricostruita restando nella finestra');
      }
    }
  });

  testWidgets(
      'TV: un passo del D-pad nella ricerca rapida non ricostruisce la riga',
      (tester) async {
    await openQuickSearch(tester);
    await focusCard(tester, 'qs_m', 0);

    // The title above the row starts on the first result; the focused card's
    // own title is already drawn by its card.
    final titles0 = titles(tester, 'Film 0');
    final titles1 = titles(tester, 'Film 1');
    final before = cards(tester, 'qs_m');
    expect(before, isNotEmpty);

    // One step right, inside the 4 visible slots: nothing in the row should
    // move — the title above the row is the only thing that reacts.
    await focusCard(tester, 'qs_m', 1);

    expect(titles(tester, 'Film 1'), greaterThan(titles1),
        reason: 'il titolo sopra la riga deve seguire il focus');
    expect(titles(tester, 'Film 0'), lessThan(titles0),
        reason: 'il titolo precedente non deve restare');
    expect(rebuilt(before, cards(tester, 'qs_m')), isEmpty,
        reason: 'card ricostruite da un solo passo del D-pad');
  });
}
