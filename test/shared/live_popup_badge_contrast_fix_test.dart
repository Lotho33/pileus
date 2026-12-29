// The live sources window wrote the sport in its own accent colour, a dark blue
// for most: "SCI ALPINO" could not be read on black (Android TV, 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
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

CatalogItem _item(String sport) => CatalogItem(
    id: 'm1',
    title: 'Finale',
    extra: {'sport_cat': sport, 'is_live': '1'}.entries);

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

/// What the text [f] is drawn on: every fill around it, over the window.
Color _behind(WidgetTester tester, Finder f) {
  final fills = <Color>[];
  for (final e
      in find.ancestor(of: f, matching: find.byType(DecoratedBox)).evaluate()) {
    final d = (e.widget as DecoratedBox).decoration;
    if (d is BoxDecoration && d.color != null) {
      fills.add(d.color!);
      if (d.color!.a == 1) break;
    }
  }
  return fills.reversed.reduce((bg, c) => Color.alphaBlend(c, bg));
}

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

  testWidgets('the sport and «MIGLIORE» can be read, whatever the sport',
      (tester) async {
    for (final sport in [
      'skiing',
      'cricket',
      'football',
      'rugby',
      'boxing',
      'darts',
      'basketball'
    ]) {
      await tester.pumpWidget(const SizedBox());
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
                    onPressed: () =>
                        showLiveEventPopup(context, 'sport', _item(sport)),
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

      for (final label in [sport.toUpperCase(), 'MIGLIORE']) {
        final f = find.text(label);
        expect(f, findsOneWidget);
        final bg = _behind(tester, f);
        final color = tester.widget<Text>(f).style!.color!;
        expect(_contrast(Color.alphaBlend(color, bg), bg),
            greaterThanOrEqualTo(4.5),
            reason: '$label, $sport');
      }
    }
  });
}
