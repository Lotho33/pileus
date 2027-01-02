// Regression test for "il poll dei download non si spegne mai sul desktop":
// DesktopShell tiene il pane Download montato in un IndexedStack per tutta la
// sessione (cambiare sezione cambia solo `index`), e `/player` viene pushato
// *sopra* la shell, che resta montata. DownloadsListCubit si fermava solo su
// `_polling` e su AppLifecycleReactor.isBackgrounded, e su Linux minimizzare
// non produce eventi di lifecycle: il risultato era un ListDownloads ogni 3 s
// fino alla chiusura dell'app, anche con un film in riproduzione.
//
// Due porte, come in live_rows_refresher.dart:_tick:
//  1. la route non è più quella corrente (player/details sopra la shell);
//  2. la sezione non è più Download (il pane non deve restare vivo).
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart' show AuthGrpcClient;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show ListDownloadsResponse, PluginInfo;
import 'package:pileus/features/media/data/continue_watching_item.dart'
    show ContinueWatchingItem;
import 'package:pileus/desktop/desktop_shell.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/data/auth_repository.dart'
    show AuthRepository;
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';

/// Conteggia solo `listDownloads` (per count) e le chiamate che la shell fa
/// all'apertura; il resto non serve ed è meglio che non arrivi al client.
class _CountingRepo extends MediaRepository {
  _CountingRepo(super.prefs, super.interceptor);

  int listDownloadsCalls = 0;

  @override
  Future<ListDownloadsResponse> listDownloads() async {
    listDownloadsCalls++;
    return ListDownloadsResponse(downloads: const []);
  }

  // 'certificate' nel messaggio: PluginBloc lo tratta come certMismatch e non
  // avvia il poll da 30 s (altrimenti il test finirebbe con un timer pendito).
  @override
  Future<List<PluginInfo>> listPlugins() =>
      throw StateError('fake certificate mismatch');

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];

  @override
  Future<Never> getMyList() =>
      throw const GrpcError.unimplemented('no my list');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _CountingRepo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor();
    repo = _CountingRepo(prefs, interceptor);
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    getIt.registerSingleton<MediaRepository>(repo);
    // L'IndexedStack della shell monta anche il pane Impostazioni, che si
    // serve di AuthBloc/SettingsRepository/ProfileManagementCubit: tutti
    // registrati (nessun RPC esce, il canale non viene mai usato).
    final authRepo = AuthRepository(
        prefs,
        AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
        interceptor);
    getIt.registerLazySingleton<AuthRepository>(() => authRepo);
    getIt.registerLazySingleton<AuthBloc>(() => AuthBloc(authRepo));
    getIt.registerLazySingleton<SettingsRepository>(
        () => SettingsRepository(prefs, interceptor, (_, __) async {}));
    getIt.registerFactory<ProfileManagementCubit>(ProfileManagementCubit.new);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
  });

  tearDown(() async {
    for (final bloc in [
      if (getIt.isRegistered<PluginBloc>()) getIt<PluginBloc>(),
      if (getIt.isRegistered<AuthBloc>()) getIt<AuthBloc>(),
    ]) {
      await bloc.close();
    }
    getIt.reset();
  });

  // La rail è etichettata a >=1000px (ResponsiveBuilder: Breakpoint.expanded).
  Future<GoRouter> mountShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const DesktopShell()),
      GoRoute(
          path: '/player',
          builder: (_, __) => const Scaffold(body: Text('player'))),
    ]);
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
        value: getIt<AuthBloc>(),
        child: MaterialApp.router(routerConfig: router)));
    // Niente pumpAndSettle: la shell ha animazioni che non si fermano mai.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return router;
  }

  Future<void> openDownloads(WidgetTester tester) async {
    // 'Download' è unico finché il pane non è montato (poi c'è anche il title
    // dell'AppBar del pane).
    await tester.tap(find.byTooltip('Download'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
  }

  // Due periodi da 3 s, con un pump vuoto per far finire ogni await.
  Future<void> twoPeriods(WidgetTester tester) async {
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
    }
  }

  testWidgets('tornando ai Video il poll dei download si ferma',
      (tester) async {
    await mountShell(tester);
    await openDownloads(tester);

    expect(repo.listDownloadsCalls, greaterThan(0),
        reason: 'il pane non ha mai chiesto i download');
    final before = repo.listDownloadsCalls;

    await tester.tap(find.text('Video'));
    await tester.pump();
    await twoPeriods(tester);

    expect(repo.listDownloadsCalls, before,
        reason: 'il pane Download resta montato e continua a pollare '
            'ogni 3 s con la sezione Home aperta');
  });

  testWidgets('con /player pushato sopra la shell il poll si ferma',
      (tester) async {
    final router = await mountShell(tester);
    await openDownloads(tester);

    final before = repo.listDownloadsCalls;
    unawaited(router.push('/player'));
    await tester.pump();
    await twoPeriods(tester);

    expect(repo.listDownloadsCalls, before,
        reason: 'la shell resta montata sotto /player e il poll continua a '
            'chiedere ListDownloads durante la riproduzione');
  });
}
