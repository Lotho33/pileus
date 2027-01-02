// Ogni finestra che si apre dal computer, sul router vero: con qualunque voce
// la si chiuda, la pagina sotto resta quella. Il navigatore delle pagine sta
// dentro la cornice della barra di ascolto, le finestre sopra: chiudere con il
// contesto sbagliato toglieva la home e lasciava lo schermo nero.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/gestures.dart' show kSecondaryButton;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError;
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart' show AuthGrpcClient;
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_home_screen.dart';
import 'package:pileus/desktop/desktop_router.dart';
import 'package:pileus/desktop/desktop_shell.dart';
import 'package:pileus/desktop/widgets/desktop_dialogs.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/audio_actions.dart';
import 'package:pileus/features/audio/presentation/now_playing_screen.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart'
    show ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';
import 'package:pileus/features/remote/remote_access_dialog.dart';
import 'package:pileus/features/remote/remote_cast.dart';
import 'package:pileus/features/settings/presentation/server_info_dialog.dart';
import 'package:pileus/shared/widgets/avatar_picker_dialog.dart';
import 'package:pileus/shared/widgets/episode_language_sheet.dart';
import 'package:pileus/shared/widgets/filter_sheet.dart';
import 'package:pileus/shared/widgets/metrics_dialog.dart';
import 'package:pileus/shared/widgets/native_pin_dialogs.dart';
import 'package:pileus/shared/widgets/text_prompt_dialog.dart';
import 'package:pileus/shared/widgets/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';

PluginInfo _plugin(String id, [String? capability]) =>
    PluginInfo(pluginId: id, name: 'Plugin $id', isReady: true, capabilities: [
      if (capability != null) capability
    ], catalogs: [
      CatalogDef(id: 'c1', name: 'Catalogo uno'),
      CatalogDef(id: 'c2', name: 'Catalogo due'),
    ]);

final _all = [
  _plugin('a'),
  _plugin('b'),
  _plugin('m', 'music'),
  _plugin('p', 'podcast'),
  _plugin('q', 'podcast'),
];

class _Repo extends MediaRepository {
  _Repo(super.prefs, super.interceptor);
  List<PluginInfo> plugins = _all;

  /// null: a server without the list.
  List<MyListItem>? mine;

  @override
  Future<List<PluginInfo>> listPlugins() async => plugins;
  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;
  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
          String pluginId, String catalogId,
          {int page = 1,
          int ttlSeconds = 0,
          bool forceRefresh = false}) async =>
      (
        catalog: CatalogResponse(items: [
          for (var i = 0; i < 12; i++)
            CatalogItem(
                id: '$catalogId$i',
                title: 'Titolo $i',
                year: 2010,
                mediaType: PluginKinds.isAudio(pluginId) ? 'music' : 'movie')
        ], hasMore: false),
        fromCache: false,
        stale: false
      );
  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool fresh = false, bool urgent = false}) async =>
      DetailsResponse(
          movie: MovieDetails(
              plot: 'Una trama che occupa più righe di testo. ' * 8,
              genres: ['Animazione', 'Fantastico']));
  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [
        ContinueWatchingItem(
            providerID: 'a',
            playableID: 'e1',
            parentID: 's1',
            title: 'Episodio 1',
            showTitle: 'La serie',
            poster: '',
            progressTime: 60,
            totalTime: 1200)
      ];
  @override
  Future<ListDownloadsResponse> listDownloads() async =>
      ListDownloadsResponse(downloads: [
        DownloadInfo(
            downloadId: 'd1',
            pluginId: 'a',
            mediaId: 'f1',
            title: 'Scaricato',
            status: 'completed')
      ]);
  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId,
          {bool fresh = false}) async =>
      StreamsResponse(sources: [
        StreamSource(id: 'x1', label: 'Uno'),
        StreamSource(id: 'x2', label: 'Due'),
      ]);
  @override
  Future<CalendarResponse> getCalendar({int days = 14}) async =>
      CalendarResponse();
  @override
  Future<List<MyListItem>> getMyList() async =>
      mine ?? (throw const GrpcError.unimplemented('no my list'));
}

class _Client extends Fake implements MediaGrpcClient {
  @override
  Future<ReleasePlaybackResponse> releasePlayback() async =>
      ReleasePlaybackResponse();
  @override
  Future<ListRemoteTargetsResponse> listRemoteTargets() async =>
      ListRemoteTargetsResponse();
}

class _Auth extends AuthRepository {
  _Auth(super.prefs, super.client, super.interceptor);
  @override
  Future<List<LocalProfile>> syncProfilesFromServer() => getLocalProfiles();
  @override
  Future<void> logout() async {}
  @override
  Future<void> lockProfile(String profileId,
      {bool forgetDevice = false}) async {}
}

const _song = AudioTrack(
    pluginId: 'm', id: 's1', title: 'Un brano', subtitle: 'Un artista');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repo repo;
  late AuthRepository auth;
  final c = AudioController.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor()..setCredentials('jwt', 'anna');
    repo = _Repo(prefs, interceptor);
    auth = _Auth(
        prefs,
        AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
        interceptor);
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(interceptor)
      ..registerSingleton<MediaRepository>(repo)
      ..registerSingleton<MediaGrpcClient>(_Client())
      ..registerLazySingleton<AuthRepository>(() => auth)
      ..registerLazySingleton<AuthBloc>(() => AuthBloc(auth))
      ..registerLazySingleton<SettingsRepository>(
          () => SettingsRepository(prefs, interceptor, (_, __) async {}))
      ..registerFactory<ProfileManagementCubit>(ProfileManagementCubit.new)
      ..registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false))
      ..registerLazySingleton<PluginBloc>(() => PluginBloc(repo))
      ..registerLazySingleton<ContinueWatchingBloc>(
          () => ContinueWatchingBloc(repo));
  });
  tearDown(() async {
    c.queue.clear();
    c.cancelSleep(); // notifies
    await getIt<PluginBloc>().close();
    await getIt<AuthBloc>().close();
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> show(WidgetTester t) async {
    t.view.physicalSize = const Size(1440, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    // With a TV chosen "Riproduci" opens the remote, not the film player.
    RemoteCast.instance.target.value = RemoteTarget(deviceId: 'tv');
    addTearDown(() => RemoteCast.instance.target.value = null);
    desktopRouter.go('/home');
    await t.pumpWidget(BlocProvider<AuthBloc>.value(
        value: getIt<AuthBloc>(),
        child: MaterialApp.router(routerConfig: desktopRouter)));
    await settle(t);
  }

  Future<void> leave(WidgetTester t) async {
    await t.runAsync(() => getIt<PluginBloc>().close());
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(minutes: 2));
  }

  final window = find.byWidgetPredicate((w) =>
      w is Dialog || w is BottomSheet || w is PopupMenuItem && w.enabled);
  // What can be pressed in it.
  List<Element> entries() => find
      .descendant(
          of: window,
          matching: find.byWidgetPredicate((w) =>
              w is ListTile && w.onTap != null ||
              w is ButtonStyleButton && w.enabled ||
              w is IconButton && w.onPressed != null ||
              w is InkWell && w.onTap != null ||
              w is TvFocusable && w.onActivate != null),
          matchRoot: true)
      .evaluate()
      .toList();

  /// Opens it once per entry, and presses that one.
  Future<void> everyWayOut(
      WidgetTester t, String name, Future<void> Function() open) async {
    final shell = t.state(find.byType(DesktopShell));
    NavigatorState root() =>
        desktopRouter.routerDelegate.navigatorKey.currentState!;
    var n = 1;
    for (var i = 0; i < n; i++) {
      // TapGuard goes by the real clock.
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 360)));
      root().popUntil((r) => r.isFirst);
      await settle(t);
      await open();
      await settle(t);
      expect(window, findsWidgets, reason: '$name: si apre');
      final all = entries();
      expect(all, isNotEmpty, reason: name);
      n = all.length;
      if (i >= n) break; // one fewer, after what the last one did
      final it = find.byElementPredicate((e) => e == all[i]);
      await t.ensureVisible(it);
      await settle(t);
      await t.tap(it, warnIfMissed: false);
      await settle(t);
      final what = '$name, voce ${i + 1} di $n';
      expect(
          desktopRouter.routerDelegate.currentConfiguration.isNotEmpty, isTrue,
          reason: what);
      expect(
          t.state(find.byType(DesktopShell, skipOffstage: false)), same(shell),
          reason: what);
      root().popUntil((r) => r.isFirst);
      desktopRouter.go('/home');
      await settle(t);
      expect(window, findsNothing, reason: what);
      expect(find.byType(DesktopHomeScreen), findsOneWidget, reason: what);
    }
  }

  // From a page's own context, as the cards and the lists do.
  BuildContext page(WidgetTester t) =>
      t.element(find.byType(DesktopHomeScreen));

  for (final entry in [
    'Riprendi',
    'Dettagli',
    'Rimuovi da Continua a guardare',
    'Annulla'
  ]) {
    testWidgets('Continua a guardare, tasto destro: $entry', (t) async {
      await show(t);
      final shell = t.state(find.byType(DesktopShell));
      await t.tap(find.text('La serie').first, buttons: kSecondaryButton);
      await settle(t);
      await t.tap(find.text(entry));
      await settle(t);
      expect(
          t.state(find.byType(DesktopShell, skipOffstage: false)), same(shell));
      // "Dettagli" opens its own, over the home still there.
      expect(window, entry == 'Dettagli' ? findsOneWidget : findsNothing);
      expect(find.byType(DesktopHomeScreen, skipOffstage: entry != 'Riprendi'),
          findsOneWidget);
      await leave(t);
    });
  }

  final film = CatalogItem(id: 'f1', title: 'Film', mediaType: 'movie');
  final live = CatalogItem(id: 'l1', title: 'Partita', mediaType: 'live');
  for (final (name, open) in <(String, void Function(BuildContext))>[
    (
      'azioni',
      (x) => showDesktopActionDialog(x, title: 'T', actions: const [
            DesktopAction('a', Icons.info, 'Uno'),
            DesktopAction('b', Icons.info, 'Due', danger: true),
          ])
    ),
    ('scheda', (x) => showDesktopItemDialog(x, 'a', film)),
    ('diretta', (x) => showDesktopLiveDialog(x, 'a', live)),
    ('server', showServerInfoDialog),
    ('tempi', showMetricsDialog),
    ('testo', (x) => showTextPrompt(x, title: 'Rinomina', initial: 'Anna')),
    ('avatar', showAvatarPicker),
    (
      'PIN',
      (x) =>
          showNativePinUnlockDialog(x, profileId: 'anna', profileName: 'Anna')
    ),
    (
      'PIN nuovo',
      (x) =>
          showNativePinSetupDialog(x, profileId: 'anna', hasExistingPin: false)
    ),
    ('PIN via', (x) => showNativePinRemoveDialog(x, profileId: 'anna')),
    (
      'filtri',
      (x) => showFilterSheet(x, centered: true, active: const {}, filters: [
            SearchFilter(id: 'g', label: 'Genere', type: 'select', options: [
              FilterOption(id: '1', label: 'Azione'),
            ])
          ])
    ),
    (
      'lingua',
      (x) => showEpisodeLanguageSheet(Navigator.of(x), pluginId: 'a', sources: [
            StreamSource(id: 'x1', label: 'Italiano'),
            StreamSource(id: 'x2', label: 'Giapponese'),
          ])
    ),
    (
      'telecomando',
      (x) => showRemoteAccessRequest(
          x, RemoteCommand(fromDeviceId: 'f', fromLabel: 'Telefono'))
    ),
    ('brano', (x) => showTrackSheet(x, _song)),
    (
      'album',
      (x) => showListSheet(
          x, 'm', CatalogItem(id: 'al', title: 'Album', mediaType: 'album'))
    ),
    ('playlist', (x) => askPlaylistName(x, now: 'Mia')),
    ('velocità', showSpeedSheet),
    ('spegnimento', showSleepSheet),
  ]) {
    testWidgets('finestra: $name', (t) async {
      await show(t);
      await everyWayOut(t, name, () async {
        open(page(t));
      });
      await leave(t);
    });
  }

  testWidgets('il menu del profilo', (t) async {
    await show(t);
    await everyWayOut(t, 'Profilo', () => t.tap(find.byTooltip('Profilo')));
    await leave(t);
  });

  testWidgets('una pagina tolta di troppo: torna la home, non il nero',
      (t) async {
    await show(t);
    // What go_router does for such a pop: a real one stops at its assert here,
    // and only the released app goes on to the black window.
    final pages = desktopRouter.routerDelegate;
    final now = pages.currentConfiguration;
    pages.currentConfiguration = now.remove(now.matches.single);
    expect(pages.currentConfiguration.isEmpty, isTrue);
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    pages.notifyListeners();
    await settle(t);
    expect(find.byType(DesktopHomeScreen), findsOneWidget);
    await leave(t);
  });
}
