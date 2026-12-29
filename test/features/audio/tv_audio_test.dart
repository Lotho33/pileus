import 'dart:io';
import 'dart:ui' as ui;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/audio_motion.dart'
    show PlayingBars;
import 'package:pileus/features/audio/presentation/tv/tv_audio_home.dart';
import 'package:pileus/features/audio/presentation/tv/tv_audio_pages.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/features/audio/presentation/tv/tv_now_playing.dart';
import 'package:pileus/features/audio/presentation/tv/tv_shelves.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:pileus/shared/utils/tap_guard.dart';
import 'package:shared_preferences/shared_preferences.dart';

CatalogItem _item(String id, String title,
        {bool dir = false, Map<String, String> x = const {}}) =>
    CatalogItem(
        id: id, title: title, mediaType: 'music', isDir: dir, extra: x.entries);

CatalogItem _song(int i) => _item('s$i', 'Canzone numero $i', x: {
      'kind': 'song',
      'artist': 'Artista ${i % 3}',
      'duration': '${180 + i}',
    });

CatalogItem _album(int i) => _item('MPRE$i', 'Album $i',
    dir: true,
    x: {'kind': 'album', 'section': 'Album', 'plot': 'Album · 2024'});

class _Repo extends MediaRepository {
  _Repo(super.prefs, super.auth);

  @override
  Future<BrowseResponse> browse(String pluginId, String parentId, String c,
          {bool cache = false}) async =>
      BrowseResponse(items: [
        for (var i = 0; i < 30; i++) _song(i),
        if (parentId.startsWith('UC'))
          for (var i = 0; i < 9; i++) _album(i),
      ]);

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(item: _item(mediaId, 'Dal server', dir: true));

  @override
  Future<List<MyListItem>> getMyList() async => const [];

  @override
  Future<List<Playlist>> getPlaylists() async => const [];
}

class _Row extends DiscoveryBloc {
  _Row(super.repo, DiscoveryState s) {
    // ignore: invalid_use_of_visible_for_testing_member
    emit(s);
  }
}

final _shots = Platform.environment['SHOTS'];

void main() {
  final c = AudioController.instance;
  final auth = AuthInterceptor();
  late _Repo repo;

  setUpAll(() async {
    if (_shots == null) return;
    Future<ByteData> f(String p) async =>
        ByteData.sublistView(await File(p).readAsBytes());
    const dir = '/opt/flutter/bin/cache/artifacts/material_fonts';
    for (final name in ['Roboto', 'DMSans', 'DM Sans']) {
      await (FontLoader(name)
            ..addFont(f('$dir/Roboto-Regular.ttf'))
            ..addFont(f('$dir/Roboto-Bold.ttf')))
          .load();
    }
    await (FontLoader('MaterialIcons')
          ..addFont(f('$dir/MaterialIcons-Regular.otf')))
        .load();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
    auth.setCredentials('jwt', 'anna');
    getIt.registerSingleton<AuthInterceptor>(auth);
    repo = _Repo(prefs, auth);
    getIt.registerSingleton<MediaRepository>(repo);
    PluginKinds.resetForTest();
    AudioPlaylists.instance.resetForTest();
    await MyList.instance.refresh();
  });
  tearDown(() => c.queue.clear());

  Future<void> show(WidgetTester tester, Widget w) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => Scaffold(body: w)),
      GoRoute(
          path: '/details/:p/:id',
          builder: (_, s) => TvAudioRoutes.details(
              s.pathParameters['p']!, s.pathParameters['id']!, s.extra)!),
    ]);
    await tester.pumpWidget(BlocProvider(
      create: (_) => ContinueWatchingBloc(repo),
      child: MaterialApp.router(
        theme: AppTheme.dark(),
        debugShowCheckedModeBanner: false,
        routerConfig: router,
        builder: (_, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child!),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (_shots == null) return;
    await tester.runAsync(() async {
      final b = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')));
      final image = await b.toImage(pixelRatio: 1.5);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey k,
      [int times = 1]) async {
    for (var i = 0; i < times; i++) {
      await tester.sendKeyEvent(k);
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  /// The text of the control with the focus.
  String focused() {
    final out = <String>[];
    void visit(Element e) {
      if (e.widget case Text(:final data?)) out.add(data);
      e.visitChildren(visit);
    }

    (FocusManager.instance.primaryFocus!.context! as Element)
        .visitChildren(visit);
    return out.join('|');
  }

  const down = LogicalKeyboardKey.arrowDown, up = LogicalKeyboardKey.arrowUp;
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;

  final plugin = PluginInfo(pluginId: 'yt', name: 'Musica', capabilities: [
    'music'
  ], catalogs: [
    CatalogDef(id: 'new', name: 'Novità', type: 'music'),
    CatalogDef(id: 'slow', name: 'In arrivo', type: 'music'),
    CatalogDef(id: 'albums', name: 'Album', type: 'music'),
  ]);

  Future<(FocusNode, List<String>)> home(WidgetTester tester) async {
    DiscoveryLoaded of(List<CatalogItem> items) => DiscoveryLoaded(items);
    for (final (id, s) in [
      ('new', of([for (var i = 0; i < 20; i++) _song(i)])),
      ('slow', const DiscoveryLoading()),
      ('albums', of([for (var i = 0; i < 9; i++) _album(i)])),
    ]) {
      getIt.registerSingleton<DiscoveryBloc>(_Row(repo, s),
          instanceName: 'yt::$id');
    }
    final node = FocusNode();
    addTearDown(node.dispose);
    final calls = <String>[];
    await show(
        tester,
        TvAudioHome(
            plugin: plugin,
            focusNode: node,
            onOpenNav: () => calls.add('nav'),
            onSearch: () => calls.add('search')));
    return (node, calls);
  }

  testWidgets('home: rows, edges, and focus back where it was', (tester) async {
    for (var i = 0; i < 6; i++) {
      AudioHistory.addRecent(AudioTrack.fromItem('yt', _song(i)));
    }
    final (node, calls) = await home(tester);
    expect(focused(), contains('Brani che ti piacciono'));
    await shot(tester, 'tv_home');
    await press(tester, right, 2);
    final there = focused();
    expect(there, contains('Canzone'));
    // The menu opened and closed.
    node.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(focused(), there);
    await press(tester, left, 2);
    expect(calls, isEmpty);
    await press(tester, left);
    expect(calls, ['nav']);
    await press(tester, up);
    expect(calls, ['nav', 'search']);
    // Down to the last row, past the one still loading.
    await press(tester, down, 6);
    expect(focused(), contains('Album 0'));
    await press(tester, right, 20);
    expect(focused(), contains('Album 8'));
    await shot(tester, 'tv_home2');
    await press(tester, up);
    expect(focused(), contains('Canzone numero 0'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a song and its album, same title: each says which it is',
      (tester) async {
    AudioHistory.addRecent(AudioTrack.fromItem(
        'yt', _item('v', 'Un gol', x: {'artist': 'Banda'})));
    AudioHistory.addRecentList(
        'yt',
        _item('MPREx', 'Un gol',
            dir: true, x: {'kind': 'album', 'plot': 'Banda'}));
    await home(tester);
    expect(find.text('Album · Banda'), findsOneWidget);
    expect(find.text('Brano · Banda'), findsOneWidget);
    await press(tester, right);
    expect(focused(), contains('Album · Banda'));
    await press(tester, right);
    expect(focused(), contains('Brano · Banda'));
    // A row of songs only: its title says it.
    expect(find.text('Brano · Artista 0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('home: OK held down', () {
    const okKey = LogicalKeyboardKey.select;
    const forget = 'Rimuovi dagli ascoltati di recente';
    setUp(() {
      for (var i = 0; i < 2; i++) {
        AudioHistory.addRecent(AudioTrack.fromItem('yt', _song(i)));
      }
      AudioHistory.addRecentList('yt', _album(7));
    });
    List<String> played() => [
          for (final i in AudioHistory.recentLists('yt')) i.id,
          for (final t in AudioHistory.recent('yt')) t.id,
        ];

    // Down, held by the clock, released over the menu.
    Future<void> hold(WidgetTester tester, {bool repeats = false}) async {
      await tester.sendKeyDownEvent(okKey);
      await tester.pump(const Duration(milliseconds: 520));
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; repeats && i < 6; i++) {
        await tester.sendKeyRepeatEvent(okKey);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.sendKeyUpEvent(okKey);
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> choose(WidgetTester tester, String label) async {
      for (var i = 0; i < 9 && !focused().contains(label); i++) {
        await press(tester, down);
      }
      expect(focused(), contains(label));
      await press(tester, okKey);
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('a song, a list, one after the other: the focus stays there',
        (tester) async {
      final (_, calls) = await home(tester);
      // Always there, and nothing to do with it.
      expect(focused(), contains('Brani che ti piacciono'));
      await press(tester, LogicalKeyboardKey.contextMenu);
      expect(find.text(forget), findsNothing);

      await press(tester, right, 2);
      expect(focused(), contains('Canzone numero 1'));
      await hold(tester, repeats: true);
      expect(find.text(forget), findsOneWidget);
      expect(played(), ['MPRE7', 's1', 's0'], reason: 'the release chose');
      await choose(tester, forget);
      expect(played(), ['MPRE7', 's0']);
      expect(focused(), contains('Canzone numero 0'));

      await hold(tester);
      await choose(tester, forget);
      expect(played(), ['MPRE7']);
      expect(focused(), contains('Album 7'));

      await hold(tester);
      await choose(tester, forget);
      expect(played(), isEmpty);
      expect(focused(), contains('Brani che ti piacciono'));
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a box that sends a held OK as many presses', (tester) async {
      await home(tester);
      await press(tester, right, 2);
      await tester.sendKeyDownEvent(okKey);
      await tester.pump(const Duration(milliseconds: 520));
      await tester.pump(const Duration(milliseconds: 60));
      for (var i = 0; i < 8; i++) {
        await tester.sendKeyUpEvent(okKey);
        await tester.sendKeyDownEvent(okKey);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.sendKeyUpEvent(okKey);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(forget), findsOneWidget, reason: 'the menu is open');
    });

    testWidgets('elsewhere: the usual actions, a short press still opens',
        (tester) async {
      await home(tester);
      // The row that isn't "Ascoltati di recente" nor made from it.
      await press(tester, down, 6);
      expect(focused(), contains('Album 0'));
      await hold(tester);
      expect(find.text('Aggiungi alla libreria'), findsOneWidget);
      expect(find.text(forget), findsNothing);
      await press(tester, left);
      expect(focused(), contains('Album 0'));
      await press(tester, okKey);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Riproduci'), findsOneWidget);
      // TapGuard goes by the real clock: the next test opens a page too.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 360)));
    });
  });

  testWidgets('home: OK on an album opens its songs; right and back left',
      (tester) async {
    await home(tester);
    await press(tester, down, 6);
    await press(tester, LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(TvAudioList), findsOneWidget);
    expect(focused(), 'Riproduci');
    await shot(tester, 'tv_album');
    await press(tester, down); // stays among the buttons
    await press(tester, up);
    for (var i = 0; i < 4 && !focused().contains('Canzone'); i++) {
      await press(tester, right);
    }
    expect(focused(), contains('Canzone numero 0'));
    await press(tester, down, 25);
    expect(focused(), contains('Canzone numero 25'));
    await shot(tester, 'tv_album2');
    await press(tester, left);
    expect(focused(), 'Riproduci');
    await press(tester, LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 600));
    expect(focused(), contains('Album 0'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('album: ↓ past the last button goes to the list, where it was',
      (tester) async {
    // Past the guard on two pages opened in a row (TapGuard: real time).
    await tester.runAsync(() => Future.delayed(TapGuard.window));
    await home(tester);
    await press(tester, down, 6);
    await press(tester, LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 600));
    expect(focused(), 'Riproduci');
    for (var i = 0; i < 4 && !focused().contains('Canzone'); i++) {
      await press(tester, down);
    }
    expect(focused(), contains('Canzone numero 0'));
    await press(tester, down, 3);
    await press(tester, left);
    for (var i = 0; i < 4 && !focused().contains('Canzone'); i++) {
      await press(tester, down);
    }
    expect(focused(), contains('Canzone numero 3'));
  });

  testWidgets('a track of another plugin with the same id is not playing',
      (tester) async {
    c.nowPlaying.value = (AudioTrack.fromItem('altro', _song(2)), '');
    addTearDown(() => c.nowPlaying.value = (null, ''));
    await show(
        tester,
        TvTrackList(tracks: [
          for (var i = 0; i < 4; i++) AudioTrack.fromItem('yt', _song(i))
        ], onOpen: (_) {}));
    expect(find.byType(PlayingBars), findsNothing);
    c.nowPlaying.value = (AudioTrack.fromItem('yt', _song(2)), '');
    await tester.pump();
    expect(find.byType(PlayingBars), findsOneWidget);
  });

  testWidgets('artist: songs and albums as rows, buttons above',
      (tester) async {
    await show(
        tester,
        TvAudioList(
            'yt', _item('UC1', 'Artista', dir: true, x: {'kind': 'artist'})));
    expect(focused(), contains('Canzone numero 0'));
    await press(tester, down);
    expect(focused(), contains('Album 0'));
    await press(tester, up, 2);
    expect(focused(), 'Riproduci');
    await shot(tester, 'tv_artist');
    await press(tester, down);
    expect(focused(), contains('Canzone numero 0'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('player: play has the focus, the queue opens and closes',
      (tester) async {
    c.queue
        .set([for (var i = 0; i < 5; i++) AudioTrack.fromItem('yt', _song(i))]);
    await show(tester, const TvNowPlaying());
    await shot(tester, 'tv_player');
    expect(find.text('Canzone numero 0'), findsOneWidget);
    await press(tester, right, 3);
    await press(tester, LogicalKeyboardKey.select);
    expect(focused(), contains('Canzone numero 1'));
    await shot(tester, 'tv_queue');
    // Past the Back of the test before (back_dispatch.dart's real clock).
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 350)));
    await press(tester, LogicalKeyboardKey.escape);
    expect(find.text('Canzone numero 1'), findsNothing);
    expect(find.byType(TvNowPlaying), findsOneWidget);
    // Up from the buttons: the bar, moved by the arrows.
    await press(tester, up);
    await press(tester, right);
    expect(find.text('0:10'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a song\'s menu: → on its row, back on it after', (tester) async {
    c.queue.set([AudioTrack.fromItem('yt', _song(40))]);
    await show(tester, TvAudioList('yt', _album(1)));
    for (var i = 0; i < 4 && !focused().contains('Canzone'); i++) {
      await press(tester, right);
    }
    await press(tester, down, 2);
    await press(tester, right);
    expect(focused(), 'Aggiungi alla coda');
    await shot(tester, 'tv_menu');
    await press(tester, LogicalKeyboardKey.select);
    expect([for (final e in c.queue.entries) e.track.id], ['s40', 's2']);
    expect(focused(), contains('Canzone numero 2'));
    // Closed without choosing.
    await press(tester, right);
    await press(tester, left);
    expect(focused(), contains('Canzone numero 2'));
    expect(c.queue.entries.length, 2);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 5));
  });

  test('a held arrow keeps a pace, a press never waits', () {
    var t = 0;
    final p = HoldPace(const Duration(milliseconds: 170),
        clock: () => Duration(milliseconds: t));
    const phys = PhysicalKeyboardKey.arrowRight;
    KeyEvent ev(String kind) => switch (kind) {
          'down' => const KeyDownEvent(
              physicalKey: phys, logicalKey: right, timeStamp: Duration.zero),
          'repeat' => const KeyRepeatEvent(
              physicalKey: phys, logicalKey: right, timeStamp: Duration.zero),
          _ => const KeyUpEvent(
              physicalKey: phys, logicalKey: right, timeStamp: Duration.zero),
        };
    for (final again in ['repeat', 'down']) {
      t += 1000;
      final steps = <int>[];
      for (var i = 0; i <= 12; i++) {
        if (p.allow(ev(i == 0 ? 'down' : again))) steps.add(i * 50);
        t += 50;
      }
      expect(steps, [0, 200, 400, 600], reason: again);
      expect(p.held, isTrue);
      p.allow(ev('up'));
    }
    // Two quick presses are two steps.
    expect(p.allow(ev('down')), isTrue);
    p.allow(ev('up'));
    t += 30;
    expect(p.allow(ev('down')), isTrue);
    expect(p.held, isFalse);
  });

  testWidgets('a row stays still until the focus nears its edge, then glides',
      (tester) async {
    lowPowerUi = true; // The glide stays with Hardware modesto.
    addTearDown(() => lowPowerUi = false);
    final node = FocusNode();
    addTearDown(node.dispose);
    await show(
        tester,
        Scaffold(
            body: TvShelves(entry: node, shelves: [
          TvShelf(
              id: 'a',
              title: 'Album',
              items: [for (var i = 0; i < 20; i++) _album(i)],
              onOpen: (_, __) {})
        ])));
    double at() => tester
        .state<ScrollableState>(find.byType(Scrollable).last)
        .position
        .pixels;
    await press(tester, right, 3);
    expect(focused(), contains('Album 3'));
    expect(at(), 0);
    await press(tester, right, 2);
    expect(at(), 0);
    await tester.sendKeyEvent(right);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final midway = at();
    await tester.pump(const Duration(milliseconds: 300));
    expect(focused(), contains('Album 6'));
    expect(midway, inExclusiveRange(0, at()));
  });

  testWidgets('player: the queue opened and closed in a hurry', (tester) async {
    c.queue.set([
      for (var i = 0; i < 5; i++)
        AudioTrack.fromItem('yt', _song(i)..posterUrl = 'https://a.it/$i.jpg')
    ]);
    await show(tester, const TvNowPlaying());
    await press(tester, right, 3);
    for (var i = 0; i < 5; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 30));
      if (focused().contains('Canzone')) {
        await tester.sendKeyEvent(left);
        await tester.pump(const Duration(milliseconds: 30));
      }
    }
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
    expect(find.byType(TvTrackList), findsOneWidget);
    // Forward and back between two covers, faster than their fade.
    for (var i = 0; i < 4; i++) {
      c.jumpTo(c.queue.entries[(i + 1) % 2]);
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a podcast has its own buttons', (tester) async {
    c.queue.set([
      const AudioTrack(
          pluginId: 'pd',
          id: 'e1',
          title: 'Un episodio',
          subtitle: 'Lo show',
          mediaType: 'podcast',
          notes: 'Di che cosa si parla. ',
          duration: Duration(minutes: 50))
    ]);
    await show(tester, const TvNowPlaying());
    await shot(tester, 'tv_podcast');
    expect(find.byIcon(Icons.shuffle_rounded), findsNothing);
    expect(find.byIcon(Icons.forward_30_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
