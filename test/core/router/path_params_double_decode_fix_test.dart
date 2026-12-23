// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/router/app_router.dart';
import 'package:pileus/features/media/presentation/browse_screen.dart';
import 'package:pileus/features/media/presentation/details_screen.dart';
import 'package:pileus/features/media/presentation/episode_detail_screen.dart';
import 'package:pileus/features/player/presentation/playback_screen.dart';

// Ids that a plugin can really hand back: one whose encoding contains %25
// (the id itself has a '%'), one whose encoding contains %2F (the id has a
// '/'), and one with a '%41' that a second decode would silently rewrite.
const _ids = <String>['50%off', 'a/b', 'a%41b', 'space id'];

void main() {
  setUp(() async {
    await getIt.reset();
    // Credentials so authGuardRedirect lets the route through and the
    // pageBuilder under test is the only thing that runs.
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'p1'));
  });

  tearDown(() => getIt.reset());

  // Attaches the router to a cheap route so go() updates the match list.
  Future<void> attachRouter(WidgetTester tester) async {
    appRouter.go('/no-such-route');
    await tester.pumpWidget(MaterialApp.router(routerConfig: appRouter));
    await tester.pumpAndSettle();
  }

  // Navigates the way every call site does: the id is already encodeComponent'd.
  Future<RouteMatch> matchFor(
      WidgetTester tester, String routePath, String location) async {
    await attachRouter(tester);
    appRouter.go(location);
    return appRouter.routerDelegate.currentConfiguration.matches
        .whereType<RouteMatch>()
        .firstWhere((m) => m.route.path == routePath);
  }

  GoRouterState stateOf(RouteMatch match) => match.buildState(
      appRouter.configuration, appRouter.routerDelegate.currentConfiguration,
      metadata: const <String, dynamic>{});

  // The widget the route's pageBuilder builds, without mounting the screen
  // itself (the screens need a full DI graph).
  Future<Widget> pageFor(
      WidgetTester tester, String routePath, String location) async {
    final match = await matchFor(tester, routePath, location);
    final page = match.route.pageBuilder!(
        tester.element(find.byType(MaterialApp)), stateOf(match));
    return (page as CustomTransitionPage).child;
  }

  testWidgets('go_router consegna al pageBuilder il segmento già decodificato',
      (tester) async {
    final match = await matchFor(tester, '/details/:pluginId/:mediaId',
        '/details/plug/${Uri.encodeComponent('a%41b')}');
    expect(stateOf(match).pathParameters['mediaId'], 'a%41b');
  });

  for (final id in _ids) {
    testWidgets(
        '/details riceve l\'id identico a quello encodeComponent\'d '
        '(${Uri.encodeComponent(id)})', (tester) async {
      final screen = await pageFor(tester, '/details/:pluginId/:mediaId',
          '/details/plug/${Uri.encodeComponent(id)}') as DetailsScreen;
      expect(screen.mediaId, id);
    });

    testWidgets(
        '/browse riceve il parentId identico '
        '(${Uri.encodeComponent(id)})', (tester) async {
      final screen = await pageFor(tester, '/browse/:pluginId/:parentId',
          '/browse/plug/${Uri.encodeComponent(id)}') as BrowseScreen;
      expect(screen.parentId, id);
    });

    testWidgets(
        '/episode riceve l\'id identico '
        '(${Uri.encodeComponent(id)})', (tester) async {
      final screen = await pageFor(tester, '/episode/:pluginId/:mediaId',
          '/episode/plug/${Uri.encodeComponent(id)}') as EpisodeDetailScreen;
      expect(screen.mediaId, id);
    });

    testWidgets(
        '/player riceve l\'id identico '
        '(${Uri.encodeComponent(id)})', (tester) async {
      final screen = await pageFor(tester, '/player/:pluginId/:mediaId',
          '/player/plug/${Uri.encodeComponent(id)}') as PlaybackScreen;
      expect(screen.mediaId, id);
    });
  }
}
