// Regression test for "il poll di PluginBloc (30 s) resta vivo con la home
// fuori scheda".
//
// MobileShell tiene le cinque schede in un solo IndexedStack sotto una
// route, quindi per una scheda nascosta né ModalRoute.isCurrent né
// AppLifecycleReactor.isBackgrounded vedono nulla: pausePolling() era
// chiamato solo dal player e dal lifecycle reactor, e listPlugins()
// continuava su gRPC ogni 30 s per una home che nessuno guardava.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart' show AuthGrpcClient;
import 'package:pileus/core/grpc/clients/media_client.dart' show PluginInfo;
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/data/auth_repository.dart'
    show AuthRepository;
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_shell.dart';

/// Conteggia solo `listPlugins` (per count); il resto non serve ed è meglio
/// che non arrivi al client (non registrato: ogni chiamata fallisce subito).
class _CountingRepo extends MediaRepository {
  _CountingRepo(super.prefs, super.interceptor);

  int listPluginsCalls = 0;

  @override
  Future<List<PluginInfo>> listPlugins() async {
    listPluginsCalls++;
    return const [];
  }

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;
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
    // L'IndexedStack della shell monta tutte le schede, che si servono di
    // AuthBloc/SettingsRepository/ProfileManagementCubit/ActivePluginController.
    final authRepo = AuthRepository(
        prefs,
        AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
        interceptor);
    getIt.registerLazySingleton<AuthRepository>(() => authRepo);
    getIt.registerLazySingleton<AuthBloc>(() => AuthBloc(authRepo));
    getIt.registerLazySingleton<SettingsRepository>(
        () => SettingsRepository(prefs, interceptor, (_, __) async {}));
    getIt.registerFactory<ProfileManagementCubit>(ProfileManagementCubit.new);
    getIt.registerLazySingleton<ActivePluginController>(
        () => ActivePluginController());
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
  });

  tearDown(() async {
    for (final bloc in [
      if (getIt.isRegistered<PluginBloc>()) getIt<PluginBloc>(),
      if (getIt.isRegistered<ContinueWatchingBloc>())
        getIt<ContinueWatchingBloc>(),
      if (getIt.isRegistered<AuthBloc>()) getIt<AuthBloc>(),
    ]) {
      await bloc.close();
    }
    getIt.reset();
  });

  // Il poll è da 30 s: un periodo con un pump vuoto per far finire l'await.
  Future<void> period(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
  }

  testWidgets('fuori dalla scheda Home il poll di PluginBloc si ferma',
      (tester) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const MobileShell()),
    ]);
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
        value: getIt<AuthBloc>(),
        child: MaterialApp.router(routerConfig: router)));
    // Niente pumpAndSettle: la shell ha animazioni che non si fermano mai.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // Il poll è un Timer periodico del bloc: va cancellato qui, la verifica
    // "A Timer is still pending" gira prima del tearDown del file.
    addTearDown(() => getIt<PluginBloc>().close());

    // Onorario: con la Home aperta il poll deve partire.
    final loaded = repo.listPluginsCalls;
    expect(loaded, greaterThan(0),
        reason: 'PluginBloc non ha mai chiesto la lista plugin');
    await period(tester);
    expect(repo.listPluginsCalls, greaterThan(loaded),
        reason: 'il poll da 30 s non parte con la Home aperta');

    // «Opzioni» è l'ultima destinazione della NavigationBar (index 4).
    await tester.tap(find.text('Opzioni'));
    await tester.pump();
    final before = repo.listPluginsCalls;

    // 6 periodi da 30 s = 3 minuti con la home fuori scheda.
    for (var i = 0; i < 6; i++) {
      await period(tester);
    }

    expect(repo.listPluginsCalls, before,
        reason: 'PluginBloc continua a chiamare listPlugins() ogni 30 s '
            'mentre la scheda Home non è quella in visualizzazione');

    // Tornando su Home il poll riprende (il contatore a profondità non deve
    // restare bloccato da chi ha messo in pausa).
    await tester.tap(find.text('Home'));
    await tester.pump();
    await period(tester);
    expect(repo.listPluginsCalls, greaterThan(before),
        reason: 'tornando su Home il poll non riprende');
  });
}