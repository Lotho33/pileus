// Regression test for "il cold start del telefono chiede ListPlugins per la
// scheda «Lista», che l'utente non ha aperto".
//
// MobileShell tiene le cinque schede in un solo IndexedStack sotto una
// route: MobileMyListScreen si monta anche se resta nascosta, e il mixin
// MyListPluginFilter (lib/features/media/plugin_filter.dart:101) chiama
// PluginDirectory.load() in initState — cioè repo.listPlugins() più
// loadPluginPrefs() — prima del primo tap. La stessa shell costruisce invece
// il Calendario solo alla prima apertura ("no request at start-up",
// mobile_shell.dart:33): «Lista» era l'unica scheda che pagava quel costo a
// ogni avvio, per lavoro che nessuno vedrà.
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
import 'package:pileus/mobile/mobile_my_list_screen.dart';
import 'package:pileus/mobile/mobile_shell.dart';

/// Conteggia solo `listPlugins` (per count); il resto non serve ed è meglio
/// che non arrivi al client (non registrato: ogni chiamata fallisce subito).
class _CountingRepo extends MediaRepository {
  _CountingRepo(super.prefs, super.interceptor);

  int listPluginsCalls = 0;

  @override
  Future<List<PluginInfo>> listPlugins() async {
    listPluginsCalls++;
    return [PluginInfo(pluginId: 'a', name: 'A')];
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

  testWidgets('«Lista» non chiede la lista plugin prima del primo tap',
      (tester) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const MobileShell()),
    ]);
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
        value: getIt<AuthBloc>(),
        child: MaterialApp.router(routerConfig: router)));
    // Niente pumpAndSettle: la shell ha animazioni che non si fermano mai.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // Il poll è un Timer periodico del bloc: va cancellato qui, la verifica
    // "A Timer is still pending" gira prima del tearDown del file.
    addTearDown(() => getIt<PluginBloc>().close());

    // Un child non selezionato dell'IndexedStack è montato ma i finder lo
    // saltano: skipOffstage false è l'unica prova che sia (o non sia) viva.
    expect(find.byType(MobileMyListScreen, skipOffstage: false), findsNothing,
        reason: '«Lista» si costruisce alla prima apertura, come il '
            'Calendario: a freddo non deve chiedere il plugin directory');

    final before = repo.listPluginsCalls;

    // «Lista» è la terza destinazione della NavigationBar (index 2).
    await tester.tap(find.text('Lista'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // loadPluginPrefs() del filter fa una gRPC vera (AuthGrpcClient.listProfiles)
    // verso un canale che in test non risponde: il timeout da 20 s della
    // ClientCall resta pendente finché non scade, e l'invariante
    // "A Timer is still pending" gira dopo il test. Lo faccio scadere qui.
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();

    expect(find.byType(MobileMyListScreen), findsOneWidget);
    expect(repo.listPluginsCalls, greaterThan(before),
        reason: 'aprendo «Lista» il filter non carica il plugin directory');
  });
}
