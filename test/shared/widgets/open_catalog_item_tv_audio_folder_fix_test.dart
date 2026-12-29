// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/perf_profile.dart' show tvUi;
import 'package:pileus/shared/utils/tap_guard.dart' show TapGuard;
import 'package:pileus/shared/widgets/open_catalog_item.dart';

/// The root the tap is made from: only a holder for a [BuildContext] under
/// the router.
class _Home extends StatelessWidget {
  const _Home();

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

CatalogItem _item(String id, String mediaType, {bool dir = false}) =>
    CatalogItem(id: id, title: 'Titolo', mediaType: mediaType, isDir: dir);

/// Taps [item] through [openCatalogItem] on a router that only marks which
/// of the two destinations it landed on: an audio/video folder is a *list*
/// (`/browse`), everything else a *page* (`/details`).
Future<void> _tapOpen(WidgetTester tester,
    {required bool tv, required CatalogItem item}) async {
  // TapGuard goes by the real clock (tap_guard.dart), which FakeAsync does
  // not fake: let the previous scenario's slot lapse or the push is swallowed.
  await tester.runAsync(() =>
      Future<void>.delayed(TapGuard.window + const Duration(milliseconds: 20)));
  tvUi = tv;
  addTearDown(() => tvUi = false);

  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, __) => const _Home()),
    GoRoute(
        path: '/details/:pluginId/:id', builder: (_, __) => const Text('page')),
    GoRoute(
        path: '/browse/:pluginId/:id', builder: (_, __) => const Text('list')),
  ]);
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));

  openCatalogItem(tester.element(find.byType(_Home)), 'plug-1', item);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
}

void main() {
  testWidgets('TV: a music folder opens its list, like every other platform',
      (tester) async {
    await _tapOpen(tester,
        tv: true, item: _item('album-42', 'music', dir: true));

    expect(find.text('list'), findsOneWidget,
        reason: 'an album is a list of songs, not a page');
    expect(find.text('page'), findsNothing);
  });

  testWidgets('TV: a podcast folder opens its list too', (tester) async {
    await _tapOpen(tester,
        tv: true, item: _item('pod-7', 'podcast', dir: true));

    expect(find.text('list'), findsOneWidget);
    expect(find.text('page'), findsNothing);
  });

  testWidgets('non-TV: a music folder opens its list (unchanged)',
      (tester) async {
    await _tapOpen(tester,
        tv: false, item: _item('album-42', 'music', dir: true));

    expect(find.text('list'), findsOneWidget);
    expect(find.text('page'), findsNothing);
  });

  testWidgets('TV: a non-audio folder still opens its list', (tester) async {
    await _tapOpen(tester, tv: true, item: _item('dir-1', '', dir: true));

    expect(find.text('list'), findsOneWidget);
    expect(find.text('page'), findsNothing);
  });

  testWidgets('TV: a music track still opens its page', (tester) async {
    await _tapOpen(tester, tv: true, item: _item('track-1', 'music'));

    expect(find.text('page'), findsOneWidget);
    expect(find.text('list'), findsNothing);
  });
}
