// Regression (TV home / menu contestuale di una card): «Riproduci» partiva
// la PRIMA sorgente listata dal plugin invece di quella che la regola delle
// preferenze sceglie.
//
// popups.dart (_CardContextMenu._fetchAndPlay) usava `res.sources.first` e
// pushava il route /player direttamente, mentre ogni altro lancio dell'app
// passa da choosePlaySource (source_preference.dart) via resolveAndPlay:
// con lingua preferita Italiana e l'inglese listado per primo, il menu
// faceva partire l'inglese mentre la pagina Details faceva partire
// l'italiano — e senza il languageNotice il player non avvisava. Il push
// diretto non passava nemmeno da PlayerLaunchGuard (un doppio tap su
// «Riproduci» pushava un route per tap) e non portava parentId/poster
// nell'extra, quindi la riga Continue Watching scriveva una serie e un
// poster vuoti.
//
// Harness: la stessa monetà della home TV di
// home_cold_start_catalogs_fix_test.dart, con un repository scripted che
// risponde con due versioni linguistiche (EN per prima, IT preferita) e
// registra il route /player pushato.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/home_screen.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Due versioni linguistiche: l'inglese per primo (l'ordine dei plugin non
/// rispecchia mai la preferenza del profilo), l'italiano — quella scelta
/// dalla regola delle preferenze.
final List<StreamSource> _sources = [
  StreamSource(id: 's_en', label: 'Inglese'),
  StreamSource(id: 's_it', label: 'Italiano'),
];

/// Il route /player pushato: id dello stream e extra del lancio.
class _Launch {
  _Launch(this.streamId, this.extra);
  final String streamId;
  final Map<String, dynamic> extra;
}

class _FakeRepo implements MediaRepository {
  final List<String> streamIds = [];

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<PluginInfo>> listPlugins() async => [
        PluginInfo(
          pluginId: 'p0',
          name: 'Plugin 0',
          catalogs: [CatalogDef(id: 'p0c0')],
        ),
      ];

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    return (
      // Un film, non vuoto: un catalogo vuoto manda la home sulla striscia
      // CW e la card del menu contestuale non viene montata.
      catalog: CatalogResponse(
        items: [
          CatalogItem(
            id: 'm1',
            title: 'Film',
            mediaType: 'movie',
            posterUrl: 'poster.jpg',
          ),
        ],
        hasMore: false,
      ),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async {
    streamIds.add(mediaId);
    return StreamsResponse(sources: _sources);
  }

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      null;

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => null;

  @override
  Future<Never> getMyList() =>
      throw const GrpcError.unimplemented('no my list');

  @override
  Future<SearchFiltersResponse> getSearchFilters(String pluginId) async =>
      SearchFiltersResponse(filters: [SearchFilter(id: 'genre')]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;
  late List<_Launch> launches;

  setUp(() async {
    repo = _FakeRepo();
    launches = [];
    // La lingua preferita del profilo: il default è già l'italiano, ma
    // scriverla la rende esplicita (il mock va instalado in setUp, mai nel
    // corpo del test).
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, interceptor, (_, __) async {}));
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
    // Una card focalizzata agenda un warm del suo stream: canWarm false →
    // nessun Timer, il probe resta deterministico.
    getIt.registerSingleton(
        StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  });

  tearDown(() async => getIt.reset());

  testWidgets(
      '«Riproduci» del menu contestuale parte la sorgente della regola, non la prima',
      (tester) async {
    // PluginBloc tiene un Timer.periodic da 30s: va chiuso prima del check
    // sui timer pendenti di flutter_test.
    addTearDown(getIt<PluginBloc>().close);
    // Un frame TV, non il default 800×600: la riga di card è
    // dimensionata sul width.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
      GoRoute(
          path: '/player/:pluginId/:streamId',
          builder: (_, state) {
            launches.add(_Launch(
              state.pathParameters['streamId']!,
              (state.extra as Map<String, dynamic>?) ?? const {},
            ));
            return const SizedBox.shrink();
          }),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // Nessun pumpAndSettle: la home ha shimmer/ticker che non si fermano.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    tester.takeException();

    // Long press sulla card (su un telecomando: Select tenuto 700 ms).
    await tester.longPress(find.byKey(const ValueKey('p0_m1_0')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final play = find.text('Riproduci');
    expect(play, findsOneWidget,
        reason: 'il menu contestuale della card non è comparso');

    await tester.tap(play);
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    tester.takeException();

    expect(repo.streamIds, ['m1'],
        reason: 'il menu non ha mai chiesto le sorgenti del film');
    expect(launches, hasLength(1),
        reason: '«Riproduci» non ha pushato nessun route player');

    final launch = launches.single;
    // Il punto del bug: la lingua preferita del profilo (italiana), non la
    // prima sorgente listata dal plugin (l'inglese).
    expect(launch.streamId, 's_it',
        reason: 'il menu ha played la prima sorgente del plugin: '
            '${launch.streamId}');
    expect(launch.extra['sourceLabel'], 'Italiano');
    // Poster e serie nell'extra: la riga ContinueWatching non resta vuota.
    expect(launch.extra['poster'], 'poster.jpg');
    expect(launch.extra.containsKey('parentId'), isTrue);
  });
}
