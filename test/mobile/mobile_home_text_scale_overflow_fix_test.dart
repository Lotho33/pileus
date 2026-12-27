// Regression (home, testo di sistema al 200%): la riga catalogo riservava un
// numero di pixel fisso per la didascalia della card (`_CatalogRow`,
// imgH + 44) senza guardare la scala di sistema. Con il testo di sistema
// ingrandito la didascalia non ci sta più dentro la box e il titolo esce
// dalla riga (RenderFlex overflowed on the bottom), su ogni misura
// (320x568, telefono orizzontale, iPad verticale e orizzontale).
//
// Il test carica il font dell'app (DMSans, asset del repo): senza, flutter_test
// usa un glyph largo ~2x e le misure in larghezza sono false positive.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogDef, CatalogItem, CatalogResponse, PluginInfo;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';

const longTitle =
    'Il signore degli anelli: la comunità dell\'anello extended edition';

const phone = Size(320, 568);
const phoneLand = Size(568, 320);
const iPadPort = Size(768, 1024);

/// Fake senza rete: catalogo con titolo lunghissimo e copertina mancante.
class _FakeRepo extends MediaRepository {
  _FakeRepo(super.prefs, super.auth);

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
          String pluginId, String catalogId,
          {int page = 1,
          int ttlSeconds = 0,
          bool forceRefresh = false}) async =>
      (
        catalog: CatalogResponse(items: [
          CatalogItem(id: 'm1', title: longTitle),
          CatalogItem(id: 'm2', title: 'Uno'),
        ], hasMore: false),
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
            CatalogDef(
                id: 'ok', name: 'Catalogo ok', disableHeroBackground: true),
          ],
        ),
      ];

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];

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
      {Size size = phone, double scale = 2.0}) async {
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
            // Scaffold: a schermo reale la home vive dentro lo Scaffold di
            // MobileShell, e senza un ancestor Material il DefaultTextStyle
            // non prende DMSans (metriche del font di prova, righe più
            // basse): senza wrapper la measure non è quella dell'app.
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

  /// Gli errori di layout raccolti: uno per voce, col primo file:riga citato.
  List<String> drain(WidgetTester tester) {
    final out = <String>[];
    for (;;) {
      final e = tester.takeException();
      if (e == null) break;
      final s = '$e';
      final where = RegExp(r'[A-Za-z_][\w/]*\.dart:\d+(?::\d+)?')
              .firstMatch(s)
              ?.group(0) ??
          '';
      out.add('${s.split('\n').first.trim()} @$where');
    }
    return out;
  }

  // Il poll di PluginBloc (30 s) resta pendito: chiuderlo dentro il corpo del
  // test, non in tearDown — l'invariante sui timer gira prima dei tearDown.
  void stopPoll() => getIt<PluginBloc>().close();

  for (final (label, size) in <(String, Size)>[
    ('320x568', phone),
    ('orizzontale 568x320', phoneLand),
    ('iPad 768x1024', iPadPort),
  ]) {
    testWidgets(
        'la riga catalogo a testo al 200% non taglia il titolo '
        '($label)', (tester) async {
      await mountHome(tester, size: size);

      expect(find.text('Catalogo ok'), findsOneWidget,
          reason: 'la riga non è mai stata costruita: il test non prova '
              'nulla');
      expect(drain(tester), isEmpty,
          reason: 'la didascalia della card non entra nella box a altezza '
              'fissa della riga');
      stopPoll();
    });
  }
}
