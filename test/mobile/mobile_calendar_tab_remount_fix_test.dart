// Regression test per «ogni passaggio sulla scheda "Calendario" ricrea lo
// schermo e rifà un ListPlugins in più».
//
// MobileShell chiaveva il CalendarScreen con ValueKey(_calendarVisits), e
// il contatore sale a ogni tap sulla scheda: chiave diversa = il Widget/State
// vecchio viene scartato e ricreato, quindi initState rifà
// PluginDirectory.load -> listPlugins() (senza cache) solo per il chip dei
// plugin, oltre a GetCalendar (quest'ultimo voluto) e a perdere posizione di
// scroll e stato in volo.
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
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CalendarResponse, PluginInfo;
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/data/auth_repository.dart'
    show AuthRepository;
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/calendar_screen.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_shell.dart';

/// Conteggia le due RPC che il calendario causa; il resto non serve ed è
/// meglio che non arrivi al client (non registrato: ogni chiamata fallisce
/// subito).
class _CountingRepo extends MediaRepository {
  _CountingRepo(super.prefs, super.interceptor);

  int listPluginsCalls = 0;
  int getCalendarCalls = 0;

  @override
  Future<List<PluginInfo>> listPlugins() async {
    listPluginsCalls++;
    return const [];
  }

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<CalendarResponse> getCalendar(
      {int days = 14, bool followedOnly = false}) async {
    getCalendarCalls++;
    return CalendarResponse();
  }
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

  // Niente pumpAndSettle: la shell ha animazioni che non si fermano mai.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  // «Calendario» è anche il titolo dentro la scheda: il testo della
  // NavigationBar va trovato solo al suo interno.
  Future<void> tapTab(WidgetTester tester, String label) async {
    await tester.tap(find.descendant(
        of: find.byType(NavigationBar), matching: find.text(label)));
    await tester.pump();
    await settle(tester);
  }

  testWidgets('tornare sulla scheda Calendario non rifà ListPlugins',
      (tester) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const MobileShell()),
    ]);
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
        value: getIt<AuthBloc>(),
        child: MaterialApp.router(routerConfig: router)));
    await settle(tester);
    // Il poll è un Timer periodico del bloc: va cancellato qui, la verifica
    // "A Timer is still pending" gira prima del tearDown del file.
    addTearDown(() => getIt<PluginBloc>().close());

    // Prima apertura: la directory dei plugin si carica una volta, e il
    // calendario parte con un GetCalendar.
    await tapTab(tester, 'Calendario');
    expect(find.byType(CalendarScreen), findsOneWidget);
    final pluginsAfterFirst = repo.listPluginsCalls;
    final calendarAfterFirst = repo.getCalendarCalls;
    expect(calendarAfterFirst, 1,
        reason: 'la prima apertura del calendario non ha chiesto GetCalendar');

    // Home -> Calendario, e ancora: il GetCalendar deve rifarsi (dati
    // freschi), ListPlugins no (serve solo al chip dei plugin).
    for (var visit = 2; visit <= 3; visit++) {
      await tapTab(tester, 'Home');
      await tapTab(tester, 'Calendario');
      expect(repo.getCalendarCalls, greaterThan(calendarAfterFirst),
          reason:
              'il passaggio n. $visit su Calendario non ha ricaricato i dati');
      expect(repo.listPluginsCalls, pluginsAfterFirst,
          reason: 'il passaggio n. $visit su Calendario ha ricreato lo '
              'schermo e rifatto un ListPlugins per il chip dei plugin');
    }

    // Le RPC vere (non contettate) lasciano un Timer di 20 s pendente:
    // lascialo scadere prima della verifica del binding.
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
  });
}
