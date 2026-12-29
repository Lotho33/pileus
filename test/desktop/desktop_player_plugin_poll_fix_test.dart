// Regression test for "il player desktop non silenzia il poll dei plugin".
//
// PluginBloc è un lazy singleton di getIt (core/di/injection.dart:310) e
// DesktopShell resta montata sotto `/player` (pushato con context.push, vedi
// il commento a desktop_shell.dart:66-69), quindi il suo Timer.periodic da
// 30 s (plugin_bloc.dart:158-162) continua a chiamare
// MediaRepository.listPlugins() per tutta la riproduzione. TV e mobile
// bracketano il poll con pausePolling/resumePolling
// (playback_screen/view.dart:308 e :1134, mobile_playback_screen.dart:306 e
// :488); lib/desktop/desktop_playback_screen.dart non lo faceva.
//
// La home del test è un placeholder: il poll non appartiene alla shell ma al
// bloc di getIt, che si arma con LoadPluginsEvent esattamente come fa
// desktop_shell.dart:82-83. Il conteggio su `listPlugins` è ciò che il server
// riceve in un round-trip.
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show PluginInfo, ProgressResponse, StreamsResponse;
import 'package:pileus/desktop/desktop_playback_screen.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_event.dart';
import 'package:pileus/features/media/bloc/plugin_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';

/// Tutto ciò che il player e la shell dietro di lui risolvono da getIt. Nessun
/// RPC esce: il canale gRPC non viene mai registrato.
Future<_CountingRepo> _setUpDI() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final interceptor = AuthInterceptor();
  final repo = _CountingRepo(prefs, interceptor);
  await getIt.reset();
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerSingleton<AuthInterceptor>(interceptor);
  getIt.registerSingleton<SettingsRepository>(
      SettingsRepository(prefs, interceptor, (_, __) async {}));
  getIt.registerSingleton<MediaRepository>(repo);
  getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
  // Costruito qui, nel body del test: un bloc creato altrove emette in uno
  // zone che il FakeAsync del test non flusha (vedi
  // test/desktop/fullscreen_state_desync_fix_test.dart).
  getIt.registerSingleton<PlaybackBloc>(PlaybackBloc(repo));
  return repo;
}

/// Il player si serve di window_manager già da initState (l'isFullScreen
/// post-frame): senza un handler il canale risponde MissingPluginException.
const MethodChannel _wmChannel = MethodChannel('window_manager');

/// Conteggia `listPlugins` (ciò che il poll manda al server) e stubba le
/// chiamate del player; il resto non serve ed è meglio che non arrivi al
/// client gRPC.
class _CountingRepo extends MediaRepository {
  _CountingRepo(super.prefs, super.interceptor);

  /// true = il server non risponde (portatile in standby, Wi-Fi che cade).
  bool offline = false;

  int listPluginsCalls = 0;

  @override
  Future<List<PluginInfo>> listPlugins() async {
    listPluginsCalls++;
    if (offline) throw StateError('no route to host');
    return const <PluginInfo>[];
  }

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse();

  @override
  Future<ProgressResponse?> updateProgress({
    required String pluginId,
    required String mediaId,
    required Duration position,
    Duration totalDuration = Duration.zero,
    String parentId = '',
    String title = '',
    String showTitle = '',
    String poster = '',
    double rating = 0.0,
    List<String> genres = const [],
    String plot = '',
    int year = 0,
    int seasonNumber = 0,
    int episodeNumber = 0,
    bool queueOffline = true,
    bool replay = false,
  }) async =>
      null;

  @override
  void releasePlayback() {}
}

/// '/home' (placeholder, dove la shell armed il poll) e il player reale pushato
/// sopra, come fa desktop_home_screen.dart.
Future<GoRouter> _mount(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
      _wmChannel, (call) async => call.method == 'isFullScreen' ? true : null);
  addTearDown(() => messenger.setMockMethodCallHandler(_wmChannel, null));

  final router = GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(
          path: '/home',
          builder: (_, __) => const Scaffold(body: Text('home placeholder'))),
      GoRoute(
        path: '/player',
        builder: (_, __) => const DesktopPlaybackScreen(
          pluginId: 'plugin-1',
          mediaId: 'media-1',
          // PlaybackBloc risponde UseDirectUrlEvent con PlaybackReady e senza
          // I/O (come in fullscreen_state_desync_fix_test.dart).
          extra: {
            'directUrl': 'http://127.0.0.1:9/files/movie.mkv',
            'directUrlContainer': 'mkv',
            'title': 'Film',
          },
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return router;
}

/// Come fa desktop_shell.dart:82-83: il load che arma il poll da 30 s.
Future<void> _armPoll(WidgetTester tester) async {
  getIt<PluginBloc>().add(const LoadPluginsEvent());
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump();
  expect(getIt<PluginBloc>().state, isA<PluginsLoaded>(),
      reason: 'senza un load riuscito PluginBloc non arma il poll: il '
          'braccio non starebbe misurando niente');
}

/// Un period da 30 s con un pump vuoto per far finire ogni await, come
/// test/desktop/desktop_downloads_poll_stops_fix_test.dart.
Future<void> _onePeriod(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 30));
  await tester.pump();
}

/// Il bloc è un singleton di getIt e il timer resta pendito: va chiuso prima
/// che il test finisca (flutter_test verifica i timer penditi in postTest).
Future<void> _closeBloc(WidgetTester tester) async {
  if (!getIt.isRegistered<PluginBloc>()) return;
  await tester.runAsync(() => getIt<PluginBloc>().close());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('con il player a schermo il poll dei plugin resta zitto',
      (tester) async {
    final repo = await _setUpDI();
    final router = await _mount(tester);
    await _armPoll(tester);
    repo.listPluginsCalls = 0; // il load iniziale è della home, non del player

    unawaited(router.push('/player'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Film'), findsOneWidget,
        reason: 'il player deve essere davvero montato');

    // 180 × 30 s = 90 minuti di film, la durata dichiarata nello scenario.
    for (var i = 0; i < 180; i++) {
      await _onePeriod(tester);
    }

    expect(repo.listPluginsCalls, 0,
        reason: 'DesktopPlaybackScreen non chiama PluginBloc.pausePolling(): '
            'il bloc resta vivo dietro il player e manda GetPlugins ogni 30 s '
            'per tutta la riproduzione (180 round-trip in 90 minuti)');

    await _closeBloc(tester);
  });

  testWidgets('con il server che cade il retry offline da 10 s si silenzia',
      (tester) async {
    final repo = await _setUpDI();
    final router = await _mount(tester);
    await _armPoll(tester);
    repo.offline = true;
    repo.listPluginsCalls = 0;

    unawaited(router.push('/player'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Film'), findsOneWidget,
        reason: 'il player deve essere davvero montato');

    for (var i = 0; i < 180; i++) {
      await _onePeriod(tester);
    }

    expect(repo.listPluginsCalls, 0,
        reason: 'il bloc va offline e riarma il retry da 10 s '
            '(plugin_bloc.dart:29): senza pausePolling sono 540 tentativi in '
            '90 minuti di film con il server irraggiungibile');

    await _closeBloc(tester);
  });

  testWidgets('uscendo dal player il poll riparte', (tester) async {
    final repo = await _setUpDI();
    final router = await _mount(tester);
    await _armPoll(tester);
    repo.listPluginsCalls = 0;

    unawaited(router.push('/player'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await _onePeriod(tester);
    expect(repo.listPluginsCalls, 0,
        reason: 'il poll deve essere silenziato mentre il player è aperto');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await _onePeriod(tester);

    expect(repo.listPluginsCalls, greaterThan(0),
        reason: 'dispose() non chiama PluginBloc.resumePolling(): la home '
            'resterebbe senza mai aggiornare la lista plugin');

    await _closeBloc(tester);
  });
}
