// Regression (ricerca, testo di sistema al 200%): la griglia dei risultati
// usa `SliverGridDelegateWithMaxCrossAxisExtent(childAspectRatio: 0.48)`,
// cioè un'altezza di cella derivata solo dalla larghezza: la didascalia della
// card (fontSize 13, height 1.25, maxLines 2 + 6 px di gap) non entra e il
// RenderFlex della cella va in overflow. La stessa griglia in
// `_liveGrid` (dirette) riserva già lo spazio con la scala di sistema: qui
// manca.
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
    show
        CatalogDef,
        CatalogItem,
        PluginInfo,
        SearchFiltersResponse,
        SearchResponse;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_search_screen.dart';

const longTitle =
    'Il signore degli anelli: la comunità dell\'anello extended edition';

const phone = Size(320, 568);
const iPadPort = Size(768, 1024);

/// Fake senza rete: ricerca con titolo lunghissimo e copertina mancante.
class _FakeRepo extends MediaRepository {
  _FakeRepo(super.prefs, super.auth);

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
  Future<SearchFiltersResponse> getSearchFilters(String pluginId) async =>
      SearchFiltersResponse(filters: const []);

  @override
  Future<SearchResponse> search(String pluginId, String query,
          {int page = 1, Map<String, String> filters = const {}}) async =>
      SearchResponse(
        items: [
          CatalogItem(id: 'm1', title: longTitle),
          CatalogItem(id: 'm2', title: 'Uno'),
        ],
        hasMore: false,
      );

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
    getIt.registerSingleton(
        StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ActivePluginController>(
        ActivePluginController.new);
    getIt<ActivePluginController>().value = 'p0';
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  Future<void> mountSearch(WidgetTester tester,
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
            // Scaffold: come in MobileShell, serve un ancestor Material per
            // il TextField e per le metriche del font dell'app.
            child: const Scaffold(body: MobileSearchScreen()),
          ),
        ),
      ]),
      theme: AppTheme.dark(),
    ));
    // Il debounce della ricerca è 350 ms: si supera a pump a 50 ms.
    await tester.enterText(find.byType(TextField).first, 'anelli');
    for (var i = 0; i < 16; i++) {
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
    ('iPad 768x1024', iPadPort),
  ]) {
    testWidgets(
        'la griglia dei risultati a testo al 200% non taglia il '
        'titolo ($label)', (tester) async {
      await mountSearch(tester, size: size);

      expect(find.text(longTitle), findsOneWidget,
          reason: 'la griglia non è mai stata costruita: il test non prova '
              'nulla');
      expect(drain(tester), isEmpty,
          reason: 'la cella della griglia non riserva la didascalia a scala '
              '200%');
      stopPoll();
    });
  }
}
