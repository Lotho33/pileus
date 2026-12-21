// Regression test: a failed OPENING search (empty query) left the user on
// «Ricerca non riuscita.» with no «Riprova» button, because the error branch
// passed onRetry: null whenever _lastQuery was still empty — while
// ErrorRetryView renders no action button at all when onRetry is null.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show SearchFilter, SearchFiltersResponse, SearchResponse;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/search_screen.dart';

/// Scripted repository: every search records its query and then fails (the
/// plugin is off), which is what drives the error state. The filter loader
/// gets one filter so it never schedules a backoff retry timer.
class _FakeRepo implements MediaRepository {
  final List<String> queries = [];

  @override
  Future<SearchResponse> search(String pluginId, String query,
      {int page = 1, Map<String, String> filters = const {}}) async {
    queries.add(query);
    throw const GrpcError.unavailable('plugin is off');
  }

  @override
  Future<SearchFiltersResponse> getSearchFilters(String pluginId) async =>
      SearchFiltersResponse(filters: [SearchFilter(id: 'genre')]);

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

  Future<void> open(WidgetTester tester, {String initialQuery = ''}) async {
    await tester.pumpWidget(MaterialApp(
      home: SearchScreen(
          pluginId: 'plugin-1',
          pluginName: 'Plugin',
          initialQuery: initialQuery),
    ));
    // Let the opening request (fired in initState) fail and the debounce
    // timer started by the query field settle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  testWidgets('the opening search fails: «Riprova» is offered', (tester) async {
    await open(tester);

    expect(find.text('Ricerca non riuscita.'), findsOneWidget);
    expect(find.text('Riprova'), findsOneWidget);
  });

  testWidgets('«Riprova» re-runs the opening (empty query) request',
      (tester) async {
    await open(tester);
    expect(repo.queries, ['']);

    await tester.tap(find.text('Riprova'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    // The retry dispatched a second request, same empty query the screen
    // opened with (a valid request: every plugin answers it by default).
    expect(repo.queries, ['', '']);
  });

  testWidgets('the same failure after a real query offers «Riprova»',
      (tester) async {
    await open(tester, initialQuery: 'dark');

    expect(find.text('Ricerca non riuscita.'), findsOneWidget);
    expect(find.text('Riprova'), findsOneWidget);
  });
}
