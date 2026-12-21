// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/router/app_router.dart';

void main() {
  setUp(() async {
    await getIt.reset();
    // Credentials so authGuardRedirect lets /download-options through and the
    // route's own pageBuilder is the thing under test.
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'p1'));
  });

  tearDown(() => getIt.reset());

  testWidgets(
      '/download-options opened without extra falls back to the not-found '
      'page instead of throwing', (tester) async {
    // `extra` only lives in memory: a deep link, a TV-web URL reload or a
    // `go()` without payload reaches this route with a null extra.
    appRouter.go('/download-options');
    await tester.pumpWidget(MaterialApp.router(routerConfig: appRouter));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Pagina non trovata'), findsOneWidget);
  });
}
