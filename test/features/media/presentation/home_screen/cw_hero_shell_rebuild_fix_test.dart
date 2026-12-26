// Regression (TV home / Continue Watching): spostarsi con il D-pad nella
// striscia «Continua a guardare» ricostruiva INTERA _StandardHomeShell, due
// volte per card (il placeholder su focus + la risposta di getDetails).
//
// Le righe catalogo regolari aggiornano `widget.displayItem`, un
// ValueNotifier (plugin_page.dart `_displayItemVN`), quindi reagisce solo il
// ValueListenableBuilder della hero. Il percorso CW invece teneva
// `_cwDisplayItem` nello State della shell e chiamava setState() su di
// essa: LayoutBuilder, _SectionHeader, _ContinueWatchingStrip e tutte le
// card in finestra venivano ricostruiti a ogni spostamento. La shell
// documenta esattamente l'inverso nel suo stesso build(): «the only thing
// that rebuilds on a D-pad move — via this ValueListenableBuilder.
// Everything below it in the Stack (section header, carousel strip) stays
// put».
//
// Probe: la striscia è privata (`part of '../home_screen.dart'`), ma la
// shell le costruisce una widget instance NUOVA a ogni build(): quindi
// `identical()` fra due pump dice se la shell si è ricostruita. La hero
// (Positioned.fill, sibling del Positioned della striscia) si può essere
// ricostruita da sola senza toccare la striscia.
//
// Si misura la sola risposta asincrona di getDetails: è l'unico momento in
// cui, oltre alla hero, non c'è nessun altro motivo legittimo per cui la
// shell debba ricostruire. Il controllo idle prima del tasto Destra
// dimostra che, a riposo, la striscia non viene ricostruita da sola —
// altrimenti il probe misurerebbe rebuild estranei.
//
// Harness: la stessa della home TV di cw_hero_redundant_details_fix_test.dart
// (che resta intatta: qui getDetails e' pilotato da un Completer invece che
// risposto subito, per decidere esattamente quando la hero si aggiorna).
import 'dart:async';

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

/// Quattro episodi iniciati della stessa serie: parentID già valorizzato,
/// playableID è un id di stream-source (una getDetails per card, quella della
/// serie — vedi cw_hero_redundant_details_fix_test.dart).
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

/// Una getDetails in volo: il test decide quando rispondere.
class _PendingDetails {
  _PendingDetails(this.mediaId);

  final String mediaId;
  final Completer<DetailsResponse> completer = Completer<DetailsResponse>();
}

/// Repository scripted: ogni getDetails resta aperta finché il probe non la
/// risponde, per fissare esattamente il momento in cui la hero CW si
/// aggiorna (e quindi quello che la shell deve o non deve ricostruire).
class _FakeRepo implements MediaRepository {
  final List<_PendingDetails> pending = [];

  List<String> get pendingIds => [for (final p in pending) p.mediaId];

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
      // onCatalogEmpty() con _activeCatalog == -1.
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
      {bool urgent = false, bool fresh = false}) {
    final p = _PendingDetails(mediaId);
    pending.add(p);
    return p.completer.future;
  }

  /// Risponde all'ultima getDetails aperta con i dettagli della serie.
  void answerLast() {
    final p = pending.removeLast();
    p.completer.complete(DetailsResponse(
      item: CatalogItem(id: p.mediaId, title: 'Show', mediaType: 'series'),
      series: SeriesDetails(plot: 'trama serie ${p.mediaId}'),
    ));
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

// La striscia CW è privata, ma il suo runtimeType è consultabile: la shell le
// costruisce una widget instance nuova a ogni proprio build().
Finder _cwStripFinder() => find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_ContinueWatchingStrip');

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
      'la risposta getDetails della hero CW aggiorna la hero senza ricostruire la striscia',
      (tester) async {
    Widget strip() => tester.widgetList<Widget>(_cwStripFinder()).single;

    // PluginBloc tiene un Timer.periodic da 30s: va chiuso prima del check
    // sui timer pendenti di flutter_test.
    addTearDown(getIt<PluginBloc>().close);
    // Un frame TV, non il default 800×600: la striscia CW è width-fractioned.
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

    // La striscia CW è salita e la card 0 è focalizzata: la sua getDetails è
    // aperta. Si risponde, così la hero di partenza è quella "arrichita".
    expect(repo.pendingIds, isNotEmpty,
        reason: 'la hero CW non ha mai chiesto i dettagli: il probe non ha '
            'raggiunto la striscia Continue Watching');
    repo.answerLast();
    await tester.pump(const Duration(milliseconds: 200));
    tester.takeException();

    // CONTROLLO: a riposo la striscia non si ricostruisce. Se fallisse, il
    // probe misurerebbe rebuild dovuti ad altro.
    final idle = strip();
    await tester.pump();
    expect(identical(strip(), idle), isTrue,
        reason: 'la shell si ricostruisce da sola a riposo: il probe non '
            'misura ciò che dice di misurare');

    // D-pad Destra: la card 1 diventa focalizzata, la hero passa al
    // placeholder e parte la getDetails della sua serie.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
    tester.takeException();
    expect(repo.pendingIds, ['series_2'],
        reason: 'probe fuori posto: getDetails in volo ${repo.pendingIds}');

    // …e la hero della card 1 è il placeholder (trama dalla riga CW).
    expect(find.textContaining('trama salvata 2'), findsWidgets);

    // Il punto del bug: far arrivare la risposta NON deve ricostruire la
    // striscia (né la shell, né l'header, né le card in finestra). Deve
    // ricostruire solo la hero.
    final before = strip();
    repo.answerLast();
    await tester.pump(const Duration(milliseconds: 200));
    tester.takeException();

    expect(identical(strip(), before), isTrue,
        reason: 'la risposta getDetails della hero CW ha ricostruito '
            '_ContinueWatchingStrip: la shell ha fatto setState() per '
            'aggiornare la hero invece di passare da un ValueNotifier, come '
            'fanno le righe catalogo regolari');

    // …e la hero si è comunque aggiornata coi dettagli della serie: la
    // correzione non ha semplicemente silenziato l'aggiornamento.
    expect(find.textContaining('trama serie series_2'), findsWidgets,
        reason: 'la hero CW non ha mai ricevuto i dettagli della serie');
  });
}