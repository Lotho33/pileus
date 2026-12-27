// Opening a source group re-shuffles every row under it, so the header the
// user just pressed OK on is no longer the row at the index its FocusNode is
// pinned to (the nodes are memoized per row index: live_event_popup.dart's
// `_rowFn(i)` / live_overlay.dart's `_fns[i]`). No onFocusChange fires — same
// node object, focus never left it — so the highlight/`_focused` index keeps
// pointing at whatever row moved into that slot, and the next OK activates
// *that* row: a source the user never chose. Reproduced on both TV pickers
// with a grouped live plugin («Canale A» / «Canale B», two players each).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/presentation/widgets/player_overlay.dart';
import 'package:pileus/shared/widgets/live_event_popup.dart';

/// A sports plugin whose sources are grouped two levels deep.
final _sources = [
  StreamSource(
      id: 's0',
      label: 'Canale A · Automatico',
      path: ['Canale A', 'Automatico']),
  StreamSource(
      id: 's1', label: 'Canale A · Player 2', path: ['Canale A', 'Player 2']),
  StreamSource(
      id: 's2',
      label: 'Canale B · Automatico',
      path: ['Canale B', 'Automatico']),
  StreamSource(
      id: 's3', label: 'Canale B · Player 4', path: ['Canale B', 'Player 4']),
];

class _LiveRepo extends MediaRepository {
  _LiveRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: _sources);
}

final _item = CatalogItem(id: 'm1', title: 'Finale', extra: const {});

/// The row that really holds the D-pad focus, i.e. the one the next OK hits.
bool _isFocused(WidgetTester tester, String rowText) =>
    Focus.of(tester.element(find.text(rowText))) ==
    FocusManager.instance.primaryFocus;

void main() {
  late _LiveRepo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repo = _LiveRepo(prefs);
    getIt.reset();
    getIt.registerSingleton<MediaRepository>(repo);
  });
  tearDown(getIt.reset);

  testWidgets(
      'TV popup: OK su «Canale B» e poi OK ri-chiude il gruppo invece di '
      'far partire una sorgente non scelta', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final pushed = <String>[];
    await tester.pumpWidget(MaterialApp.router(
      routerConfig: GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => Scaffold(
            body: Center(
              child: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => showLiveEventPopup(context, 'sport', _item),
                  child: const Text('apri'),
                ),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/player/:pluginId/:streamId',
          builder: (_, state) {
            pushed.add(state.pathParameters['streamId'] ?? '');
            return const SizedBox.shrink();
          },
        ),
      ]),
    ));

    tester
        .widget<ElevatedButton>(find.byType(ElevatedButton))
        .onPressed!
        .call();
    await tester.pumpAndSettle();
    expect(find.text('SORGENTI'), findsOneWidget);

    // Down to the last row: the «Canale B» header, with «Canale A» open.
    expect(find.text('Canale B (2)'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(_isFocused(tester, 'Canale B (2)'), isTrue,
        reason: 'il D-pad non è sull\'intestazione che l\'utente sta '
            'per aprire');

    // OK: «Canale B» si apre, le righe sotto «Canale A» spariscono e
    // l'intestazione toccherà scende a indice 1.
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Player 4'), findsOneWidget);
    expect(_isFocused(tester, 'Canale B (2)'), isTrue,
        reason: 'l\'evidenziazione e il focus sono rimasti sull\'indice 3, '
            'che dopo il toggle è la riga «Player 4»');

    // Second OK: should close «Canale B», must not play anything.
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(pushed, isEmpty,
        reason: 'il secondo OK ha fatto partire la sorgente s3 '
            '(«Canale B · Player 4») che l\'utente non ha mai scelto');
  });

  testWidgets('overlay TV: OK su «Canale B» e poi OK non cambia sorgente',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final switched = <String>[];
    final overlayKey = GlobalKey<PlayerLiveOverlayState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        backgroundColor: Colors.black,
        body: PlayerLiveOverlay(
          key: overlayKey,
          sourceLabel: 'Canale A · Automatico',
          liveSources: _sources.map((s) => s.id).toList(),
          liveSourceLabels: _sources.map((s) => s.label).toList(),
          liveSourcePaths: _sources.map((s) => s.path.toList()).toList(),
          onBack: () {},
          onOpenSettings: () {},
          onRestart: () {},
          onSwitchSource: (id, label) => switched.add(id),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // The user's path to the panel: Left lands on «Sorgente», OK opens it.
    overlayKey.currentState!.requestInitialFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('SORGENTI'), findsOneWidget);

    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(_isFocused(tester, 'Canale B'), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Player 4'), findsOneWidget);
    expect(_isFocused(tester, 'Canale B'), isTrue,
        reason: '«_focusedRow = rowIndex» punta all\'indice vecchio: '
            'l\'evidenziazione resta sulla riga che il toggle ha spostato');

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(switched, isEmpty,
        reason: 'il secondo OK ha selezionato s3 («Canale B · Player 4»)');
    expect(find.text('SORGENTI'), findsOneWidget);
  });
}
