// Regression (home, «Continua a guardare»): la rimozione mostrava
// «Rimosso da Continua a guardare» subito, senza leggere l'esito. Su
// sessione scaduta o profilo bloccato `MediaRepository
// .removeFromContinueWatching` risponde `false` e il bloc rimette la card al
// suo posto: l'utente aveva una conferma di successo su un'azione che non era
// avvenuta, e il titolo tornava riga dopo. Qui si monta la vera home del
// telefono (stessashape di `mobile_home_catalog_error_fix_test`) con un
// repository che rifiuta la cancellazione, e si asserisce il messaggio.
// Shape dell'harness come `mobile_home_catalog_error_fix_test.dart`.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/desktop/desktop_home_screen.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogResponse,
        PluginInfo,
        SearchFilter,
        SearchFiltersResponse;
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/continue_watching_event.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Una sola card in coda, senza poster (nessuna immagine di rete in un test)
/// e un catalogo vuoto: la riga «Continua a guardare» è l'unica cosa montata.
class _FakeRepo implements MediaRepository {
  /// Come il server su un profilo bloccato da un altro dispositivo.
  bool refuseRemoval = true;
  int removalCalls = 0;

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    return (
      catalog: CatalogResponse(items: const [], hasMore: false),
      fromCache: false,
      stale: false,
    );
  }

  @override
  Future<List<PluginInfo>> listPlugins() async => [_plugin()];

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      [_item()];

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => null;

  @override
  Future<bool> removeFromContinueWatching(
      {required String providerID, required String playableID}) async {
    removalCalls++;
    return !refuseRemoval;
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

ContinueWatchingItem _item() => const ContinueWatchingItem(
      providerID: 'p0',
      playableID: 'm1',
      parentID: '',
      title: 'Titolo uno',
      poster: '',
      progressTime: 30,
      totalTime: 100,
    );

PluginInfo _plugin() => PluginInfo(
      pluginId: 'p0',
      name: 'Plugin 0',
      isReady: true,
      catalogs: [
        // disableHeroBackground: nessun hero, nessuna RPC extra.
        CatalogDef(id: 'ok', name: 'Catalogo ok', disableHeroBackground: true),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;

  setUp(() async {
    repo = _FakeRepo();
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerLazySingleton<ActivePluginController>(
        ActivePluginController.new);
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
    // Il sheet della card la usa per scaldare lo stream: canWarm false →
    // nessun Timer pendito (vedi stream_warmer.dart).
    getIt.registerLazySingleton<StreamWarmer>(
        () => StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  });

  tearDown(() async => getIt.reset());

  // Il poll di PluginBloc (30 s) resta pendito: chiuderlo dentro il corpo del
  // test, non in tearDown — l'invariante sui timer gira prima dei tearDown.
  void stopPoll() => getIt<PluginBloc>().close();

  Future<void> mountHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(414, 894);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Lo Scaffold viene dal MobileShell in produzione: senza un Scaffold
    // descendente ScaffoldMessenger.showSnackBar asserisce.
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: MobileHomeScreen())),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // Niente pumpAndSettle: la home ha animazioni che non si fermano mai.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Titolo uno'), findsOneWidget,
        reason: 'la card di «Continua a guardare» non è montata');
  }

  /// Long press sulla card → sheet → «Rimuovi da Continua a guardare».
  Future<void> confirmRemoval(WidgetTester tester) async {
    // TapGuard tiene un timestamp *reale* condiviso da tutta l'app: la
    // finestra di 350 ms di un test precedente farebbe scadere il long press
    // del successivo (nessun sheet, nessuna voce di rimozione).
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)));
    await tester.longPress(find.text('Titolo uno'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Rimuovi da Continua a guardare'), findsOneWidget,
        reason: 'il sheet con la voce di rimozione non è aperto');
    await tester.tap(find.text('Rimuovi da Continua a guardare'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('una rimozione rifiutata non mostra il messaggio di successo',
      (tester) async {
    repo.refuseRemoval = true;
    await mountHome(tester);
    await confirmRemoval(tester);

    expect(repo.removalCalls, 1, reason: 'la rimozione non è mai partita');
    expect(find.text('Rimosso da Continua a guardare'), findsNothing,
        reason: 'il server ha rifiutato la rimozione: la conferma di '
            'successo è un messaggio sbagliato');
    expect(find.text('Rimozione non riuscita'), findsOneWidget,
        reason: 'il rifiuto non è mai comunicato all\'utente');
    // Il bloc rimette la card al suo posto: il messaggio e la riga devono
    // dire la stessa cosa, non «sparita e poi riapparita».
    expect(find.text('Titolo uno'), findsWidgets,
        reason: 'la card rifiutata non è tornata alla sua posizione');
    stopPoll();
  });

  testWidgets('una rimozione accettata conferma come prima', (tester) async {
    repo.refuseRemoval = false;
    await mountHome(tester);
    await confirmRemoval(tester);

    expect(repo.removalCalls, 1);
    expect(find.text('Rimosso da Continua a guardare'), findsOneWidget);
    expect(find.text('Titolo uno'), findsNothing,
        reason: 'la card accettata è rimasta in riga');
    stopPoll();
  });

  // Stessa `_remove` sul desktop (menu della card → «Rimuovi»), con lo
  // Scaffold del DesktopShell.
  Future<void> mountDesktopHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // La shell è quella a mandare il LoadContinueWatchingEvent: qui tocca
    // farlo prima di montare la home.
    getIt<ContinueWatchingBloc>().add(const LoadContinueWatchingEvent());
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (_, __) => Scaffold(
          body: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: getIt<PluginBloc>()),
              BlocProvider.value(value: getIt<ContinueWatchingBloc>()),
            ],
            child: DesktopHomeScreen(plugin: _plugin()),
          ),
        ),
      ),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Titolo uno'), findsOneWidget,
        reason: 'la card di «Continua a guardare» non è montata');
  }

  testWidgets('desktop: una rimozione rifiutata non conferma il successo',
      (tester) async {
    repo.refuseRemoval = true;
    await mountDesktopHome(tester);
    await confirmRemoval(tester);

    expect(repo.removalCalls, 1, reason: 'la rimozione non è mai partita');
    expect(find.text('Rimosso da Continua a guardare'), findsNothing,
        reason: 'il server ha rifiutato la rimozione: la conferma di '
            'successo è un messaggio sbagliato');
    expect(find.text('Rimozione non riuscita'), findsOneWidget,
        reason: 'il rifiuto non è mai comunicato all\'utente');
    stopPoll();
  });
}
