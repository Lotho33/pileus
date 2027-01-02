// «Cerca» dal menu del computer: il cursore è già nel campo, ogni volta che la
// si sceglie; nascosta, la pagina lo lascia (resta montata nell'IndexedStack).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart' show AuthGrpcClient;
import 'package:pileus/core/grpc/clients/media_client.dart' show PluginInfo;
import 'package:pileus/features/media/data/continue_watching_item.dart'
    show ContinueWatchingItem;
import 'package:pileus/desktop/audio/desktop_audio_frame.dart';
import 'package:pileus/desktop/desktop_search_screen.dart';
import 'package:pileus/desktop/desktop_shell.dart';
import 'package:pileus/desktop/widgets/desktop_nav_rail.dart';
import 'package:pileus/desktop/widgets/desktop_top_bar.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/data/auth_repository.dart'
    show AuthRepository;
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';

class _Repo extends MediaRepository {
  _Repo(super.prefs, super.interceptor);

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

  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor();
    repo = _Repo(prefs, interceptor);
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
  Future<void> mountShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      ShellRoute(
          builder: (_, state, child) =>
              DesktopAudioFrame(path: state.uri.path, child: child),
          routes: [
            GoRoute(path: '/', builder: (_, __) => const DesktopShell()),
          ]),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
        value: getIt<AuthBloc>(),
        child: MaterialApp.router(routerConfig: router)));
    // Niente pumpAndSettle: la shell ha animazioni che non si fermano mai.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Finder field() => find.descendant(
      of: find.byType(DesktopSearchScreen, skipOffstage: false),
      matching: find.byType(EditableText, skipOffstage: false),
      skipOffstage: false);
  bool focused(WidgetTester tester) =>
      tester.widget<EditableText>(field()).focusNode.hasFocus;
  Future<void> choose(WidgetTester tester, String section) async {
    await tester
        .tap(section == 'Video' ? find.text(section) : find.byTooltip(section));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('scelta dal menu ha il cursore, lasciata non più',
      (tester) async {
    await mountShell(tester);
    expect(focused(tester), isFalse, reason: 'nascosta non lo prende');

    await choose(tester, 'Cerca');
    expect(focused(tester), isTrue);

    // Away without a click outside the field, which alone takes it away.
    final bar = tester.widget<DesktopTopBar>(find.byType(DesktopTopBar));
    bar.onSection(DesktopSection.home);
    await tester.pump();
    await tester.pump();
    expect(focused(tester), isFalse);

    await choose(tester, 'Cerca');
    expect(focused(tester), isTrue, reason: 'anche tornandoci');
  });

  testWidgets('di nuovo «Cerca» con la pagina già aperta', (tester) async {
    await mountShell(tester);
    await choose(tester, 'Cerca');
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    expect(focused(tester), isFalse);
    await choose(tester, 'Cerca');
    expect(focused(tester), isTrue);
  });

  testWidgets('con un brano lo spazio nel campo non è play/pausa',
      (tester) async {
    final c = AudioController.instance;
    c.recover = () async => false;
    c.recoverPause = Duration.zero;
    addTearDown(c.queue.clear);
    bool touched() => c.playing || c.loading || c.error != null;
    await mountShell(tester);
    await choose(tester, 'Cerca');
    c.queue.set(const [
      AudioTrack(pluginId: 'yt', id: 's1', title: 'Brano', subtitle: 'Artista')
    ]);
    c.cancelSleep(); // notifies
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(touched(), isFalse);

    await choose(tester, 'Video');
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(touched(), isTrue);
    await tester.pump(const Duration(minutes: 5));
  });
}
