// Home desktop di un plugin di musica o podcast: il grande riquadro dei film
// restava in cima, vuoto (canzoni e podcast non hanno uno sfondo). Le righe
// devono partire dall'alto; un plugin di film il riquadro lo tiene.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogDef, CatalogItem, CatalogResponse, DetailsResponse, PluginInfo;
import 'package:pileus/desktop/desktop_home_screen.dart';
import 'package:pileus/desktop/widgets/desktop_hero.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRepo implements MediaRepository {
  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
          String pluginId, String catalogId,
          {int page = 1,
          int ttlSeconds = 0,
          bool forceRefresh = false}) async =>
      (
        catalog: CatalogResponse(items: [
          CatalogItem(id: 'a', title: 'Primo'),
          CatalogItem(id: 'b', title: 'Secondo'),
        ], hasMore: false),
        fromCache: false,
        stale: false,
      );

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    getIt.registerSingleton<MediaRepository>(_FakeRepo());
    PluginKinds.resetForTest();
  });

  tearDown(() async => getIt.reset());

  Future<void> mountHome(WidgetTester tester, List<String> capabilities) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final plugin = PluginInfo(
      pluginId: 'p0',
      name: 'Plugin 0',
      isReady: true,
      capabilities: capabilities,
      catalogs: [CatalogDef(id: 'c0', name: 'Prima riga')],
    );
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (_, __) => Scaffold(
          body: BlocProvider(
            create: (_) => ContinueWatchingBloc(getIt()),
            child: DesktopHomeScreen(plugin: plugin),
          ),
        ),
      ),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  for (final kind in ['music', 'podcast']) {
    testWidgets('$kind: niente riquadro, le righe partono dall\'alto',
        (tester) async {
      await mountHome(tester, [kind]);

      expect(find.byType(DesktopHero), findsNothing);
      expect(tester.getTopLeft(find.text('Prima riga')).dy, lessThan(100));
      expect(find.text('Primo'), findsWidgets,
          reason: 'senza riquadro anche il primo elemento sta nella riga');
    });
  }

  testWidgets('un plugin di film tiene il riquadro', (tester) async {
    await mountHome(tester, []);

    expect(find.byType(DesktopHero), findsOneWidget);
    expect(tester.getTopLeft(find.text('Prima riga')).dy, greaterThan(400));
  });
}
