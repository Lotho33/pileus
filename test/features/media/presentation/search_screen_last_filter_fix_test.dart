// Regression test: the search screen opens with an empty-query request fired
// straight from initState — it never goes through _submit, so _lastQuery
// stays ''. _applyFilter gated its dispatch on
// `_lastQuery.isNotEmpty || _activeFilters.isNotEmpty`, so switching the LAST
// filter off with an empty query dispatched nothing: the funnel button showed
// 0 filters and no chips, while the previous (filtered) results stayed on
// screen until the user typed something.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogItem, SearchFilter, SearchFiltersResponse, SearchResponse;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/search_screen.dart';

/// Scripted repository: records every (query, filters) pair and answers the
/// empty/default search with «Default 0» and any filtered one with
/// «Filtrato 0», so a stale filtered list is visible on screen. One boolean
/// filter is offered, which is what the panel toggles.
class _FakeRepo implements MediaRepository {
  final List<String> queries = [];
  final List<Map<String, String>> filters = [];

  @override
  Future<SearchResponse> search(String pluginId, String query,
      {int page = 1, Map<String, String> filters = const {}}) async {
    queries.add(query);
    this.filters.add(Map.from(filters));
    final filtered = filters.isNotEmpty;
    return SearchResponse(items: [
      CatalogItem(
          id: filtered ? 'f' : 'd',
          title: filtered ? 'Filtrato 0' : 'Default 0'),
    ]);
  }

  @override
  Future<SearchFiltersResponse> getSearchFilters(String pluginId) async =>
      SearchFiltersResponse(
          filters: [SearchFilter(id: 'solo', label: 'Solo', type: 'bool')]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUp(() {
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  // The screen animates a spinner while loading, so pumpAndSettle would never
  // settle — step the clock explicitly instead.
  Future<void> step(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  Future<void> open(WidgetTester tester, {String initialQuery = ''}) async {
    await tester.pumpWidget(MaterialApp(
      home: SearchScreen(
          pluginId: 'plugin-1',
          pluginName: 'Plugin',
          initialQuery: initialQuery),
    ));
    await step(tester);
  }

  Future<void> openPanel(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.tune_rounded));
    await tester.pump();
  }

  Future<void> toggle(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump();
  }

  testWidgets(
      'TV: togliere l\'ultimo filtro a query vuota ricerca la lista di default',
      (tester) async {
    await open(tester);

    // The screen opened with the empty-query (plugin default) search.
    expect(repo.queries, ['']);
    expect(find.text('Default 0'), findsWidgets);

    await openPanel(tester);
    expect(find.text('Non attivo'), findsOneWidget);

    // Filter ON: dispatched, and the filtered answer is on screen.
    await toggle(tester, 'Non attivo');
    expect(repo.queries, ['', '']);
    expect(repo.filters.last, {'solo': 'true'});
    expect(find.text('Filtrato 0'), findsWidgets);

    // Filter OFF again — the last active filter is removed.
    await toggle(tester, 'Attivo');

    // Without the fix _applyFilter returns without dispatching: the request
    // list stops at two entries and «Filtrato 0» stays under a 0-filter
    // funnel button.
    expect(repo.queries, ['', '', '']);
    expect(repo.filters.last, isEmpty);
    expect(find.text('Default 0'), findsWidgets);
    expect(find.text('Filtrato 0'), findsNothing);
  });

  testWidgets(
      'control: togliere l\'ultimo filtro dopo una query ricerca di nuovo',
      (tester) async {
    await open(tester, initialQuery: 'dark');
    expect(repo.queries, ['dark']);

    await openPanel(tester);
    await toggle(tester, 'Non attivo');
    expect(repo.filters.last, {'solo': 'true'});
    expect(find.text('Filtrato 0'), findsWidgets);

    await toggle(tester, 'Attivo');
    // Same query, filters gone — this path already worked before the fix.
    expect(repo.queries, ['dark', 'dark', 'dark']);
    expect(repo.filters.last, isEmpty);
    expect(find.text('Default 0'), findsWidgets);
  });
}
