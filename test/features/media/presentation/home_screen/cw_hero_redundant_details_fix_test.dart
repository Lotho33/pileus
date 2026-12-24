// Regression (TV home / Continue Watching): la hero di ogni episodio
// focalizzato costava DUE getDetails invece di uno.
//
// _fetchCwHero() chiedeva sempre i dettagli dell'episodio
// (providerID, playableID) e poi, in sequenza, quelli del serie
// (providerID, parentID). Il primo risultato — `episodeResp` — viene
// leggere solo per `if (parentId.isEmpty) parentId = episodeResp.item
// .showId`: quando parentID è già memorizzato nella riga CW (il caso
// normale) la chiamata è puro traffico sprecato, e sequenziale, quindi
// raddoppia la latenza prima che logo/fanart/trama della serie arrivino
// in hero. Con playableID che spesso è uno stream-source id che lato
// server fallisce, ci si mette anche un RTT d'errore di troppo.
//
// Harness: la stessa monterà della home TV di
// home_cold_start_catalogs_fix_test.dart, con un repository scripted che
// registra ogni getDetails. Si monta la Home (che salta sulla striscia CW
// al primo resolve del bloc) e si scorre con D-pad Destra come fa un
// telecomando Android TV.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/home_screen.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';

/// Quattro episodi iniciati della stessa serie: parentID già valorizzato
/// (la riga CW l'ha salvato), playableID è un id di stream-source.
const _epCount = 4;

List<ContinueWatchingItem> _cwItems() => [
      for (var i = 1; i <= _epCount; i++)
        ContinueWatchingItem(
          providerID: 'p1',
          playableID: 'ep_$i',
          parentID: 'series_$i',
          title: 'Episodio $i',
          showTitle: 'Show $i',
          poster: '',
          progressTime: 100,
          totalTime: 200,
          plot: 'trama salvata $i',
        ),
    ];

/// Repository scripted: registra ogni getDetails con l'id richiesto.
class _FakeRepo implements MediaRepository {
  final List<String> detailsIds = [];

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<PluginInfo>> listPlugins() async => [
        PluginInfo(
          pluginId: 'p1',
          name: 'Plugin 1',
          catalogs: [CatalogDef(id: 'p1c0')],
        ),
      ];

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    return (
      // Un item, non vuoto: un catalogo vuoto farebbe scattare
      // onCatalogEmpty() con _activeCatalog == -1 (la striscia CW è già
      // salita a -1) e la riga vuota non c'entra con questo probe.
      catalog: CatalogResponse(
        items: [CatalogItem(id: 'cat_1', title: 'Card', posterUrl: '')],
        hasMore: false,
      ),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      _cwItems();

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => null;

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
      {bool urgent = false, bool fresh = false}) async {
    detailsIds.add(mediaId);
    // Nessun logoUrl: logoMetaPending() è falso, quindi l'hero di una card
    // già in cache non viene rifetched (una chiamata per card, non una per
    // rebuild).
    return DetailsResponse(
      item: CatalogItem(id: mediaId, title: 'Show', mediaType: 'series'),
      series: SeriesDetails(plot: 'trama serie $mediaId'),
    );
  }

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

  setUp(() {
    // ←/→ dentro una riga passano da RowHoldPacer.mayStep: un reset lo
    // lascia pronto a ogni press.
    RowHoldPacer.reset();
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
    // La card CW focalizzata agenda un warm del suo stream: canWarm false
    // → nessun Timer, e il probe resta deterministico.
    getIt.registerSingleton(
        StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  });

  tearDown(() async => getIt.reset());

  testWidgets(
      'una card CW con parentID già noto fa UN solo getDetails (quello della serie)',
      (tester) async {
    // PluginBloc tiene un Timer.periodic da 30s (poll dello stato dei
    // plugin): va chiuso prima del check sui timer pendenti di flutter_test.
    addTearDown(getIt<PluginBloc>().close);
    // Un frame TV, non il default 800×600: la striscia CW e la side nav sono
    // dimensionate sul width.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // Nessun pumpAndSettle: la home ha shimmer/ticker che non si fermano.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    tester.takeException();

    // La prima card è già focalizzata all'apertura della striscia.
    expect(repo.detailsIds, isNotEmpty,
        reason: 'la hero CW non ha mai chiesto i dettagli: il probe non ha '
            'raggiunto la striscia Continue Watching');

    // D-pad Destra sulle altre tre card, come su un telecomando.
    for (var i = 0; i < _epCount - 1; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();
      tester.takeException();
    }

    // Il punto del bug: nessuna chiamata a playableID (uno stream-source id
    // che lato server spesso fallisce) quando parentID è già noto.
    final wasted = repo.detailsIds.where((id) => id.startsWith('ep_')).toList();
    expect(wasted, isEmpty,
        reason: 'getDetails(playableID) ancora chiamato per episodi con '
            'parentID già valorizzato: ${repo.detailsIds.join(', ')}');

    // …e ogni card ha comunque la sua serie: la correzione non deve aver
    // privato l'hero dei dettagli.
    expect(repo.detailsIds.toSet(), {
      for (var i = 1; i <= _epCount; i++) 'series_$i',
    });
    expect(repo.detailsIds.length, lessThanOrEqualTo(_epCount),
        reason:
            'più di una getDetails per card: ${repo.detailsIds.join(', ')}');
  });
}
