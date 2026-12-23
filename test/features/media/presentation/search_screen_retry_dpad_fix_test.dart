// Regression test: after a failed search «Riprova» existed but no D-pad path
// reached it. The on-screen keyboard claims Down for itself (its _KeyButton
// always passes a non-null onDown, so TvFocusable reports the event handled),
// and search_screen's onNavigateDown only moved focus when _firstResultFocus
// was set — which the DiscoveryError branch clears — while ErrorRetryView was
// built with autofocus: false. Net effect on a TV: Down did nothing forever
// and the retry button was reachable only with a pointer.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

/// The Focus node of the nearest Focus around the rendered «Riprova» label —
/// ErrorRetryView owns its button's node privately, so it can't be named
/// any other way from a test.
FocusNode retryFocusOf(WidgetTester tester) =>
    Focus.of(tester.element(find.text('Riprova')));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUp(() {
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  /// Opens the screen with a real query, lets it fail, and returns once the
  /// error state is on screen with focus still inside the keyboard.
  Future<void> openFailedSearch(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: SearchScreen(
          pluginId: 'plugin-1', pluginName: 'Plugin', initialQuery: 'dark'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(find.text('Ricerca non riuscita.'), findsOneWidget);
    expect(find.text('Riprova'), findsOneWidget);
  }

  testWidgets('TV: dopo una ricerca fallita «Riprova» si raggiunge col D-pad',
      (tester) async {
    await openFailedSearch(tester);

    final retry = retryFocusOf(tester);
    // Precondition of the bug: the button is on screen but nothing focuses
    // it, and primary focus sits inside the keyboard grid.
    expect(FocusManager.instance.primaryFocus, isNot(retry));

    // The letters grid has 6 rows, so a handful of Downs is enough to walk
    // out of the bottom of it — the report needed 7.
    var pressed = 0;
    while (FocusManager.instance.primaryFocus != retry && pressed < 10) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      pressed++;
    }

    expect(FocusManager.instance.primaryFocus, retry,
        reason: 'Down dalla tastiera non porta il focus su «Riprova» '
            '($pressed Down premuti)');

    // Focused means reachable: Select activates it and dispatches the retry.
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(repo.queries, ['dark', 'dark']);
  });

  testWidgets('TV: scendendo su «Riprova» la tastiera recede', (tester) async {
    await openFailedSearch(tester);
    expect(find.byKey(const ValueKey('kb-visible')), findsOneWidget);

    final retry = retryFocusOf(tester);
    for (var i = 0;
        i < 10 && FocusManager.instance.primaryFocus != retry;
        i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }

    expect(FocusManager.instance.primaryFocus, retry);
    // The error view takes the space the keyboard was eating: it only stays
    // up while there's something below it worth revealing.
    expect(find.byKey(const ValueKey('kb-hidden')), findsOneWidget);
  });
}
