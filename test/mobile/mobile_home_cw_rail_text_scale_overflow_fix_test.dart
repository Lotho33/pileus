// Regression (home del telefono, testo di sistema al 200%): la riga
// «Continua a guardare» (_CwRail) riserva una box di altezza fissa
// (240*9/16 + 58) sotto la card. La card è un poster 16:9 più la riga
// «serie · SxEy» e il titolo: con il testo di sistema ingrandito le due righe
// non entrano più nella box e il testo esce dalla riga (RenderFlex overflowed
// on the bottom). _CatalogRow sulla stessa home usa già captionBoxHeight per
// la sua riserva; la riga CW no.
//
// Come nel test della riga catalogo: si carica il font dell'app (DMSans),
// senza cui flutter_test usa glyph più larghi/alte e la misura è falsata.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogDef, CatalogResponse, PluginInfo;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';

/// Due voci del plugin aperto, con la sovrastampa «serie» e il badge
/// «SxEy»: sono le due righe di testo che stanno sotto il poster.
List<ContinueWatchingItem> cwItems() => [
      const ContinueWatchingItem(
        providerID: 'p0',
        playableID: 's1',
        parentID: 's1',
        title: 'Episodio 5 - La compagnia dell\'anello',
        poster: '',
        progressTime: 300,
        totalTime: 1200,
        showTitle: 'Il signore degli anelli',
        seasonNumber: 1,
        episodeNumber: 5,
      ),
      const ContinueWatchingItem(
        providerID: 'p0',
        playableID: 's2',
        parentID: '',
        title: 'Un titolo molto lungo che non sta su una riga',
        poster: '',
        progressTime: 0,
        totalTime: 0,
      ),
    ];

/// Fake senza rete: catalogo vuoto e «Continua a guardare» con due voci.
class _FakeRepo extends MediaRepository {
  _FakeRepo(super.prefs, super.auth);

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
          String pluginId, String catalogId,
          {int page = 1,
          int ttlSeconds = 0,
          bool forceRefresh = false}) async =>
      (
        catalog: CatalogResponse(items: const [], hasMore: false),
        fromCache: false,
        stale: false,
      );

  @override
  Future<List<PluginInfo>> listPlugins() async => [
        PluginInfo(
          pluginId: 'p0',
          name: 'Plugin 0',
          isReady: true,
          catalogs: [
            CatalogDef(id: 'ok', name: 'Catalogo ok'),
          ],
        ),
      ];

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      cwItems();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUpAll(() async {
    final loader = FontLoader(AppTheme.bodyFont);
    for (final f in const [
      'DMSans-Regular',
      'DMSans-Medium',
      'DMSans-SemiBold',
      'DMSans-Bold',
    ]) {
      loader.addFont(rootBundle.load('assets/fonts/DMSans/$f.ttf'));
    }
    await loader.load();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await getIt.reset();
    repo = _FakeRepo(prefs, AuthInterceptor());
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, getIt<AuthInterceptor>(), (_, __) async {}));
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerLazySingleton<ActivePluginController>(
        ActivePluginController.new);
    getIt<ActivePluginController>().value = 'p0';
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  Future<void> mountHome(WidgetTester tester,
      {Size size = const Size(390, 844), double scale = 2.0}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp.router(
      routerConfig: GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (ctx, _) => MediaQuery(
            data: MediaQuery.of(ctx)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: const Scaffold(body: MobileHomeScreen()),
          ),
        ),
      ]),
      theme: AppTheme.dark(),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Gli errori di layout raccolti: uno per voce (takeException() è
  /// distruttivo, una sola chiamata perderebbe gli altri).
  List<String> drain(WidgetTester tester) {
    final out = <String>[];
    for (;;) {
      final e = tester.takeException();
      if (e == null) break;
      out.add('$e'.split('\n').first.trim());
    }
    return out;
  }

  // Il poll di PluginBloc (30 s) resta pendito: chiuderlo dentro il corpo del
  // test, non in tearDown — l'invariante sui timer gira prima dei tearDown.
  void stopPoll() => getIt<PluginBloc>().close();

  for (final (label, size, scale) in <(String, Size, double)>[
    ('telefono 390x844', const Size(390, 844), 2.0),
    ('telefono 320x568', const Size(320, 568), 2.0),
    ('iPad 768x1024', const Size(768, 1024), 2.0),
  ]) {
    testWidgets(
        'la riga «Continua a guardare» a testo al 200% non '
        'taglia il titolo ($label)', (tester) async {
      await mountHome(tester, size: size, scale: scale);

      expect(find.text('Continua a guardare'), findsOneWidget,
          reason: 'la riga non è mai stata costruita: il test non prova '
              'nulla');
      expect(
          find.text('Episodio 5 - La compagnia dell\'anello'), findsOneWidget);
      expect(drain(tester), isEmpty,
          reason: 'le righe di testo della card CW non entrano nella box '
              'di altezza fissa della riga');
      stopPoll();
    });
  }

  testWidgets(
      'la riga «Continua a guardare» a testo al 100% resta '
      'come prima', (tester) async {
    await mountHome(tester, scale: 1.0);
    expect(find.text('Continua a guardare'), findsOneWidget);
    expect(drain(tester), isEmpty);
    stopPoll();
  });
}
