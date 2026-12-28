// Regression test: on TV, a failed quick-search rendered plain empty space
// under the keyboard (the DiscoveryError branch fell through to
// SizedBox.shrink) — no reason shown, and no «Riprova» anywhere to reach,
// so the user could only try again by retyping the whole query. The area now
// shows the friendly reason plus a «Riprova» chip that the keyboard's Down
// lands on and Select activates.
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
import 'package:pileus/features/media/presentation/widgets/quick_search_area.dart';

/// Scripted repository: every search records its query and then fails, which
/// is what drives the DiscoveryError state. The filter loader (called once
/// from initState) gets a canned answer so nothing else schedules a timer.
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

/// The Focus node around the rendered «Riprova» label — the error row owns
/// its node privately, so this is the only way to name it from a test.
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

  /// Opens quick search the way the home does, types «DA» on the on-screen
  /// keyboard and waits out the 350 ms debounce, so the search has failed
  /// and the error state is on screen.
  Future<void> openFailedSearch(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final barFocus = FocusNode();
    addTearDown(barFocus.dispose);
    final controller = QuickSearchController();

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: QuickSearchArea(
              pluginId: 'plugin-1',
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
    // Focus handoff (microtask) + expand animation + keyboard landing.
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    await tester.tap(find.text('D'));
    await tester.tap(find.text('A'));
    await tester.pump(const Duration(milliseconds: 400)); // debounce
    await tester.pump();
    await tester.pump();

    expect(repo.queries, ['DA'], reason: 'la ricerca non è stata inviata');
  }

  testWidgets('TV: una ricerca rapida fallita mostra il motivo e «Riprova»',
      (tester) async {
    await openFailedSearch(tester);

    // The reason, in the same friendly wording as the home/desktop rows.
    expect(find.text('Operazione non riuscita: server non raggiungibile.'),
        findsOneWidget);
    // And a retry control — not just empty space.
    expect(find.text('Riprova'), findsOneWidget);
  });

  testWidgets('TV: «Riprova» si raggiunge col D-pad e ripete la ricerca',
      (tester) async {
    await openFailedSearch(tester);
    final retry = retryFocusOf(tester);

    // Precondition of the bug: the chip exists but nothing can reach it —
    // primary focus sits inside the keyboard grid.
    expect(FocusManager.instance.primaryFocus, isNot(retry));

    // The letters grid has 6 rows (forceUppercase: no shift/enter row), so
    // a handful of Downs walks out of the bottom of it onto the chip.
    var pressed = 0;
    while (FocusManager.instance.primaryFocus != retry && pressed < 10) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      pressed++;
    }
    expect(FocusManager.instance.primaryFocus, retry,
        reason: 'Down dalla tastiera non porta il focus su «Riprova» '
            '($pressed Down premuti)');

    // Focused means reachable: Select activates it and re-dispatches.
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(repo.queries, ['DA', 'DA'],
        reason: '«Riprova» non ha ripetuto la ricerca fallita');
  });
}
