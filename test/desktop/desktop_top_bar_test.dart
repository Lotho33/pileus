// La cornice del computer: i tipi e le pagine in alto, i plugin di lato solo
// nella home e solo se c'è da scegliere. Tutto dentro la finestra più piccola.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'dart:io';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError;
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart' show AuthGrpcClient;
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/audio/desktop_audio_frame.dart';
import 'package:pileus/desktop/desktop_home_screen.dart';
import 'package:pileus/desktop/desktop_shell.dart';
import 'package:pileus/desktop/widgets/desktop_hero.dart';
import 'package:pileus/desktop/widgets/desktop_plugin_column.dart';
import 'package:pileus/desktop/widgets/desktop_top_bar.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/now_playing_screen.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart'
    show ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:pileus/features/media/presentation/widgets/plugin_nav.dart'
    show PluginIcon;
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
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
      const [];
  @override
  Future<ListDownloadsResponse> listDownloads() async =>
      ListDownloadsResponse();
  @override
  Future<CalendarResponse> getCalendar({int days = 14}) async =>
      CalendarResponse();
  @override
  Future<List<MyListItem>> getMyList() async =>
      mine ?? (throw const GrpcError.unimplemented('no my list'));
}

class _Client extends Fake implements MediaGrpcClient {
  @override
  Future<ListRemoteTargetsResponse> listRemoteTargets() async =>
      ListRemoteTargetsResponse();
}

class _Auth extends AuthRepository {
  _Auth(super.prefs, super.client, super.interceptor);
  @override
  Future<List<LocalProfile>> syncProfilesFromServer() => getLocalProfiles();
}

/// With a folder in SHOTS: what it looks like, as pictures.
final _shots = Platform.environment['SHOTS'];

const _song = AudioTrack(
    pluginId: 'm', id: 's1', title: 'Un brano', subtitle: 'Un artista');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repo repo;
  late AuthRepository auth;
  final c = AudioController.instance;

  setUpAll(() async {
    Future<ByteData> f(String p) async =>
        ByteData.sublistView(await File(p).readAsBytes());
    await (FontLoader('DMSans')
          ..addFont(f('assets/fonts/DMSans/DMSans-Regular.ttf'))
          ..addFont(f('assets/fonts/DMSans/DMSans-SemiBold.ttf'))
          ..addFont(f('assets/fonts/DMSans/DMSans-Bold.ttf')))
        .load();
    if (_shots == null) return;
    await (FontLoader('MaterialIcons')
          ..addFont(f('/opt/flutter/bin/cache/artifacts/material_fonts/'
              'MaterialIcons-Regular.otf')))
        .load();
  });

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

  Future<void> show(WidgetTester t,
      {Size size = const Size(1440, 900), double text = 1}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final router = GoRouter(initialLocation: '/home', routes: [
      ShellRoute(
          builder: (_, state, child) =>
              DesktopAudioFrame(path: state.uri.path, child: child),
          routes: [
            GoRoute(path: '/home', builder: (_, __) => const DesktopShell()),
          ]),
    ]);
    addTearDown(router.dispose);
    await t.pumpWidget(BlocProvider<AuthBloc>.value(
        value: getIt<AuthBloc>(),
        child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(brightness: Brightness.dark, fontFamily: 'DMSans'),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(text)),
                child: child!),
            routerConfig: router)));
    await settle(t);
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (_shots == null) return;
    await expectLater(
        find.byType(MaterialApp), matchesGoldenFile('$_shots/$name.png'));
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await settle(t);
  }

  // Its polls stop before the test checks that no timer is left.
  Future<void> leave(WidgetTester t) async {
    await t.runAsync(() => getIt<PluginBloc>().close());
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  }

  final column = find.byType(DesktopPluginColumn);
  const pages = [
    'Cerca',
    'La mia lista',
    'Calendario',
    'Download',
    'Telecomando',
    'Impostazioni',
    'Profilo'
  ];
  bool lit(WidgetTester t, String label) =>
      t
          .getSemantics(find.bySemanticsLabel(label).first)
          .flagsCollection
          .isSelected
          .toBoolOrNull() ??
      false;

  testWidgets('i tipi del server in alto, di lato i plugin di quello aperto',
      (t) async {
    final sem = t.ensureSemantics();
    await show(t);
    await shot(t, 'film-1440');
    expect(find.text('Plugin a'), findsOneWidget);
    expect(find.text('Plugin b'), findsOneWidget);
    expect(find.text('Plugin m'), findsNothing);
    expect(lit(t, 'Video'), isTrue);
    expect(lit(t, 'Plugin a'), isTrue);
    await tap(t, find.text('Plugin b'));
    expect(lit(t, 'Plugin b'), isTrue);

    // One plugin of music: nothing to choose, the page takes the room.
    await tap(t, find.text('Musica'));
    await shot(t, 'musica-1440');
    expect(column, findsNothing);
    expect(t.getTopLeft(find.byType(DesktopHomeScreen)).dx, 0);

    await tap(t, find.text('Podcast'));
    expect(find.text('Plugin q'), findsOneWidget);
    expect(find.text('Plugin b'), findsNothing);

    // Back where each was left.
    await tap(t, find.text('Video'));
    expect(lit(t, 'Plugin b'), isTrue);
    sem.dispose();
    await leave(t);
  });

  for (final width in [880.0, 1440.0]) {
    testWidgets('$width: logo, icone dei plugin e pagine su una verticale',
        (t) async {
      repo.mine = [
        MyListItem(
            pluginId: 'a', mediaId: 'x', title: 'Mio', mediaType: 'movie')
      ];
      await show(t, size: Size(width, 900));
      final edge = t
          .getRect(find
              .descendant(
                  of: find.byType(DesktopTopBar),
                  matching: find.byType(SvgPicture))
              .first)
          .left;
      expect(edge, DesktopTopBar.edge);
      final icons =
          find.descendant(of: column, matching: find.byType(PluginIcon));
      expect(icons, findsWidgets);
      for (final i in icons.evaluate()) {
        expect(t.getRect(find.byWidget(i.widget)).left, edge);
      }
      final items = find.descendant(of: column, matching: find.byType(InkWell));
      expect(t.getRect(items.first).left, greaterThanOrEqualTo(12));
      // The first one starts where the home's box does.
      expect(t.getRect(items.first).top, DesktopTopBar.height);
      expect(
          t.getRect(find.byType(DesktopHomeScreen)).top, DesktopTopBar.height);
      for (final (page, text) in [
        ('La mia lista', 'La mia lista'),
        ('Calendario', 'Calendario'),
        ('Download', 'Download'),
        ('Impostazioni', 'Impostazioni'),
      ]) {
        await tap(t, find.byTooltip(page));
        await settle(t);
        expect(t.getRect(find.text(text).first).left, moreOrLessEquals(edge),
            reason: page);
      }
      await tap(t, find.byTooltip('Cerca'));
      await settle(t);
      expect(t.getRect(find.byType(TextField).hitTestable()).left, edge);
      await leave(t);
    });
  }

  testWidgets('la colonna si comprime e si riapre, e resta come la si lascia',
      (t) async {
    double home() => t
        .getRect(find
            .descendant(
                of: find.byType(DesktopHomeScreen),
                matching: find.byType(DesktopHero))
            .first)
        .left;
    await show(t);
    final wide = home();
    final icon = t
        .getRect(find
            .descendant(of: column, matching: find.byType(PluginIcon))
            .first)
        .topLeft;
    expect(
        t.getRect(find.byIcon(Icons.keyboard_double_arrow_left_rounded)).left,
        DesktopTopBar.edge);
    final button = t.getRect(find.byTooltip('Comprimi'));
    await tap(t, find.byTooltip('Comprimi'));
    await settle(t);
    await shot(t, 'compressa');
    expect(find.descendant(of: column, matching: find.text('Plugin a')),
        findsNothing);
    expect(find.byTooltip('Plugin a'), findsOneWidget);
    expect(t.getRect(column).width, 44);
    expect(wide - home(), 220 - 44);
    // Nothing else moved: another click opens it again.
    expect(
        t
            .getRect(find
                .descendant(of: column, matching: find.byType(PluginIcon))
                .first)
            .topLeft,
        icon);
    expect(t.getRect(find.byTooltip('Espandi')), button);
    await t.pumpWidget(const SizedBox.shrink());

    await show(t); // the next start
    expect(t.getRect(column).width, 44);
    await tap(t, find.byTooltip('Espandi'));
    await settle(t);
    expect(home(), wide);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());

    await show(t, size: const Size(880, 560));
    expect(t.getRect(column).width, 44);
    expect(find.byTooltip('Comprimi'), findsNothing);
    expect(find.byTooltip('Espandi'), findsNothing);
    await leave(t);
  });

  testWidgets('un tipo che il server non ha non c\'è', (t) async {
    repo.plugins = [_plugin('a')];
    await show(t);
    await shot(t, 'un-plugin');
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('Musica'), findsNothing);
    expect(find.text('Podcast'), findsNothing);
    expect(column, findsNothing);
    expect(t.getTopLeft(find.byType(DesktopHero)).dx, 0);
    await leave(t);
  });

  testWidgets('le pagine: accese in alto, senza colonna, la home resta viva',
      (t) async {
    final sem = t.ensureSemantics();
    await show(t);
    final home = t.state(find.byType(DesktopHomeScreen));
    final at = t.getRect(find.byType(DesktopHomeScreen));
    for (final page in pages.take(6)) {
      await tap(t, find.byTooltip(page));
      expect(lit(t, page), isTrue, reason: page);
      expect(lit(t, 'Video'), isFalse, reason: page);
      expect(column, findsNothing, reason: page);
      expect(t.takeException(), isNull, reason: page);
      await shot(t, 'pagina-$page');
    }
    final hidden = find.byType(DesktopHomeScreen, skipOffstage: false);
    expect(t.state(hidden), same(home));
    // Not laid out again on the way out, nor on the way back.
    expect(t.getRect(hidden), at);
    await tap(t, find.text('Video'));
    expect(column, findsOneWidget);
    expect(lit(t, 'Impostazioni'), isFalse);
    await tap(t, find.byTooltip('Profilo'));
    expect(find.text('Cambia profilo'), findsOneWidget);
    sem.dispose();
    await leave(t);
  });

  testWidgets('una pagina audio aperta: accanto ai plugin, la barra si legge',
      (t) async {
    final sem = t.ensureSemantics();
    await show(t);
    await tap(t, find.text('Podcast'));
    expect(find.semantics.byLabel(RegExp('Catalogo uno')), findsOne);
    DesktopAudioUi.instance.pages.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('puntate'))));
    await settle(t);
    await shot(t, 'podcast-pagina');
    expect(find.semantics.byLabel('puntate'), findsOne);
    expect(find.semantics.byLabel('Musica'), findsOne);
    expect(find.semantics.byLabel('Plugin q'), findsOne);
    expect(find.semantics.byLabel(RegExp('Catalogo uno')), findsNothing);
    expect(lit(t, 'Podcast'), isTrue);
    expect(t.getRect(find.text('puntate')).left,
        greaterThanOrEqualTo(t.getRect(column).right));
    // The same kind again: back to its home.
    await tap(t, find.text('Podcast'));
    await settle(t); // its way out
    expect(find.text('puntate'), findsNothing);
    sem.dispose();
    await leave(t);
  });

  testWidgets('il profilo ha la sua iniziale, e segue il nome nuovo',
      (t) async {
    Future<void> save(String name) => getIt<SharedPreferences>().setString(
        'local_profiles', '[{"profileId":"anna","profileName":"$name"}]');
    await save('Anna');
    await show(t);
    final me = find.descendant(
        of: find.byType(DesktopTopBar), matching: find.text('A'));
    expect(me, findsOneWidget);
    await save('Zoe');
    AuthRepository.profilesSaved.value++;
    await settle(t);
    expect(
        find.descendant(
            of: find.byType(DesktopTopBar), matching: find.text('Z')),
        findsOneWidget);
    await leave(t);
  });

  for (final (size, text) in [
    (const Size(880, 560), 1.0),
    (const Size(880, 560), 1.5),
    (const Size(1000, 620), 1.0),
    (const Size(1240, 700), 1.0),
    (const Size(1920, 1080), 1.0),
  ]) {
    testWidgets(
        'finestra ${size.width}x${size.height}, testo x$text: '
        'tutto dentro e niente sopra altro', (t) async {
      repo.plugins = [
        for (var i = 0; i < 20; i++) _plugin('v$i'),
        _plugin('m', 'music'),
        _plugin('p', 'podcast'),
      ];
      await show(t, size: size, text: text);
      final n = '${size.width.round()}x${size.height.round()}-$text';
      await shot(t, 'film-$n');
      expect(t.takeException(), isNull);
      final bar = [
        for (final k in ['Video', 'Musica', 'Podcast'])
          t.getRect(find
              .ancestor(of: find.text(k), matching: find.byType(InkWell))
              .first),
        for (final p in pages) t.getRect(find.byTooltip(p)),
      ];
      for (var i = 0; i < bar.length; i++) {
        expect(bar[i].right, lessThanOrEqualTo(size.width));
        expect(bar[i].bottom, lessThanOrEqualTo(DesktopTopBar.height));
        if (i > 0) expect(bar[i].left, greaterThanOrEqualTo(bar[i - 1].right));
      }
      final side = t.getRect(column);
      expect(side.bottom, lessThanOrEqualTo(size.height));
      expect(side.width, size.width < 1000 ? 44 : 220);
      // The last of many is a scroll away.
      final last = find.descendant(
          of: column,
          matching: size.width < 1000
              ? find.byTooltip('Plugin v19')
              : find.text('Plugin v19'));
      await t.scrollUntilVisible(last, 200,
          scrollable: find
              .descendant(of: column, matching: find.byType(Scrollable))
              .first);
      await settle(t);
      expect(last.hitTestable(), findsOneWidget);

      // With a song: the queue goes under the bar, that doesn't move.
      await tap(t, find.text('Musica'));
      c.queue.set(const [_song]);
      c.cancelSleep(); // notifies
      await settle(t);
      if (find.byType(QueueList).evaluate().isEmpty) {
        await tap(t, find.byTooltip('Coda'));
      }
      await shot(t, 'coda-$n');
      expect(t.takeException(), isNull);
      expect(t.getTopLeft(find.byType(QueueList)).dy,
          greaterThan(DesktopTopBar.height));
      expect(t.getRect(find.byTooltip('Profilo')), bar.last);
      await tap(t, find.byTooltip('Profilo'));
      expect(find.text('Cambia profilo'), findsOneWidget);
      if (size.width >= 1240) {
        expect(t.getRect(find.byType(DesktopHomeScreen)).right,
            size.width - DesktopAudioFrame.panelWidth);
      }
      await leave(t);
    });
  }
}
