// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_settings_pane.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/data/plugin_prefs.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';

/// Impostazioni → Plugin when the server is unreachable and nothing is
/// cached: _PluginSectionState._load() used to swallow the error and set
/// `_loaded = true` anyway, so the section rendered an empty
/// ReorderableListView — the same thing the screen looks like when the
/// server really has no plugins, with no message and no «Riprova». The only
/// way back was leaving the section and re-entering it (initState is the
/// only caller of _load).
class _PluginListRepo extends MediaRepository {
  _PluginListRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  int listAllCalls = 0;
  bool failFirst = false;

  @override
  Future<List<PluginInfo>> listAllPlugins() async {
    listAllCalls++;
    if (failFirst && listAllCalls == 1) {
      throw const GrpcError.unavailable('server unreachable');
    }
    return _plugins;
  }

  @override
  Future<PluginPrefs> loadPluginPrefs() async => const PluginPrefs();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// PluginInfo's factory is not const.
final List<PluginInfo> _plugins = [
  PluginInfo(pluginId: 'zeta', name: 'Zeta', reachable: true),
  PluginInfo(pluginId: 'alpha', name: 'Alpha', reachable: true),
];

AuthRepository _buildRepo(SharedPreferences prefs) => AuthRepository(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), AuthInterceptor()),
      AuthInterceptor(),
    );

/// DesktopSettingsPane.build reads AuthBloc's activeProfileId and creates a
/// ProfileManagementCubit; the plugin section itself only needs
/// MediaRepository. Stubbing the bloc's state avoids running the real
/// AppStartedEvent handler.
class _StubAuthBloc extends AuthBloc {
  _StubAuthBloc(this.activeProfileId) : super(getIt<AuthRepository>());

  final String activeProfileId;

  @override
  AuthState get state =>
      AuthenticatedState(jwt: 'jwt', activeProfileId: activeProfileId);
}

Future<_PluginListRepo> _pumpPluginsSection(WidgetTester tester,
    {bool failFirst = false}) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  // The section nav is a fixed 220 px column and the test font is wider than
  // the real one: at scale 1 the nav labels overflow the Row.
  tester.platformDispatcher.textScaleFactorTestValue = 0.6;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await getIt.reset();
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerLazySingleton<AuthRepository>(() => _buildRepo(prefs));
  getIt.registerFactory<ProfileManagementCubit>(ProfileManagementCubit.new);
  getIt.registerSingleton<SettingsRepository>(
      SettingsRepository(prefs, AuthInterceptor(), (_, __) async {}));
  final repo = _PluginListRepo(prefs)..failFirst = failFirst;
  getIt.registerSingleton<MediaRepository>(repo);
  addTearDown(getIt.reset);

  final bloc = _StubAuthBloc('p1');
  addTearDown(bloc.close);
  await tester.pumpWidget(BlocProvider<AuthBloc>.value(
    value: bloc,
    child: const MaterialApp(
      home: Scaffold(body: DesktopSettingsPane()),
    ),
  ));
  await tester.pump();
  await tester.tap(find.text('Plugin'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return repo;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('con il server che risponde la sezione elenca i plugin',
      (tester) async {
    final repo = await _pumpPluginsSection(tester);

    expect(repo.listAllCalls, 1);
    expect(find.text('Zeta'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Riprova'), findsNothing);
  });

  testWidgets(
      'un listAllPlugins fallito mostra un errore con «Riprova» '
      'invece di una sezione vuota', (tester) async {
    final repo = await _pumpPluginsSection(tester, failFirst: true);
    expect(repo.listAllCalls, 1);

    expect(find.text('Zeta'), findsNothing);
    // Not the "server has no plugins" screen: the failure is on screen...
    expect(find.text('Plugin non caricati.'), findsOneWidget);
    final retry = find.widgetWithText(TextButton, 'Riprova');
    expect(retry, findsOneWidget);
    // ...and it does not retry on its own.
    await tester.pump(const Duration(seconds: 60));
    expect(repo.listAllCalls, 1);
    expect(find.text('Plugin non caricati.'), findsOneWidget);

    // Pressing «Riprova» re-issues the load and the section fills up.
    await tester.tap(retry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(repo.listAllCalls, 2);
    expect(find.text('Zeta'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Plugin non caricati.'), findsNothing);
  });
}
