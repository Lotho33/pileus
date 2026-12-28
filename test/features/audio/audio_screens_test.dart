import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/core/utils/media_type.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/artist_screen.dart';
import 'package:pileus/features/audio/presentation/audio_actions.dart';
import 'package:pileus/features/audio/presentation/audio_collection_screen.dart';
import 'package:pileus/features/audio/presentation/audio_home.dart';
import 'package:pileus/features/audio/presentation/audio_library.dart';
import 'package:pileus/features/audio/presentation/audio_routes.dart';
import 'package:pileus/features/audio/presentation/cover_art.dart';
import 'package:pileus/features/audio/presentation/now_playing_screen.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:pileus/features/media/new_episodes.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:shared_preferences/shared_preferences.dart';

CatalogItem _item(String id, String title,
        {bool dir = false, Map<String, String> x = const {}}) =>
    CatalogItem(
        id: id, title: title, mediaType: 'music', isDir: dir, extra: x.entries);

CatalogItem _song(int i) => _item('s$i', 'Canzone numero $i', x: {
      'kind': 'song',
      'artist': 'Artista ${i % 3}',
      'artist_id': 'UC${i % 3}',
      'radio_id': 'RDAMVMs$i',
      'duration': '${180 + i}',
    });

class _Repo extends MediaRepository with _Playlists {
  _Repo(super.prefs, super.auth);
  final stored = <String, MyListItem>{};
  bool refuse = false;

  @override
  Future<BrowseResponse> browse(String pluginId, String parentId, String c,
      {bool cache = false}) async {
    if (parentId.startsWith('UC')) {
      return BrowseResponse(items: [
        for (var i = 0; i < 8; i++) _song(i),
        for (var i = 0; i < 5; i++)
          _item('MPRE$i', 'Album $i',
              dir: true,
              x: {'kind': 'album', 'section': 'Album', 'plot': 'Album · 2024'}),
        for (var i = 0; i < 3; i++)
          _item('UC9$i', 'Simile $i',
              dir: true, x: {'kind': 'artist', 'section': 'Artisti simili'}),
      ]);
    }
    return BrowseResponse(items: [for (var i = 0; i < 12; i++) _song(i)]);
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(
          item: _item(mediaId, 'Artista famoso', dir: true, x: {
        'kind': 'artist',
        'listeners': '3,2 Mln di ascoltatori mensili',
        'plot': 'Una lunga biografia. ' * 12,
      }));

  @override
  Future<List<MyListItem>> getMyList() async => stored.values.toList();

  @override
  Future<void> setInMyList(MyListItem item, {required bool inList}) async {
    if (refuse) throw Exception('no');
    inList ? stored[item.mediaId] = item : stored.remove(item.mediaId);
  }
}

/// A server with playlists.
mixin _Playlists on MediaRepository {
  final lists = <String, Playlist>{};
  Object? playlistError;
  var _n = 0;
  void _check() {
    if (playlistError case final e?) throw e;
  }

  @override
  Future<List<Playlist>> getPlaylists() async {
    _check();
    return [
      for (final p in lists.values)
        p.clone()
          ..count = p.items.length
          ..items.clear()
    ];
  }

  @override
  Future<Playlist> getPlaylist(String id) async {
    _check();
    final p = lists[id] ?? (throw const GrpcError.notFound());
    return p.clone()..count = p.items.length;
  }

  @override
  Future<Playlist> savePlaylist(Playlist p, {bool setItems = false}) async {
    _check();
    if (p.id.isEmpty) {
      final made = p.clone()..id = 'p${_n++}';
      return lists[made.id] = made;
    }
    final now = lists[p.id]!;
    if (p.name.isNotEmpty) now.name = p.name;
    if (setItems) {
      now.items
        ..clear()
        ..addAll(p.items);
    }
    return now;
  }

  @override
  Future<int> addToPlaylist(String id, List<CatalogItem> items) async {
    _check();
    final now = lists[id]!;
    final fresh = [
      for (final i in items)
        if (!now.items.any((x) => x.id == i.id)) i
    ];
    now.items.addAll(fresh);
    return fresh.length;
  }

  @override
  Future<void> deletePlaylist(String id) async {
    _check();
    lists.remove(id);
  }
}

final _shots = Platform.environment['SHOTS'];

void main() {
  final c = AudioController.instance;
  final auth = AuthInterceptor();
  late _Repo repo;
  final playlists = AudioPlaylists.instance;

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

  Future<void> show(WidgetTester tester, Widget w, {double text = 1.4}) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(BlocProvider(
      create: (_) => ContinueWatchingBloc(repo),
      child: MaterialApp(
        theme: AppTheme.dark(),
        debugShowCheckedModeBanner: false,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(text)),
          child: RepaintBoundary(key: const ValueKey('shot'), child: child!),
        ),
        home: w,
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

  for (final text in [1.0, 1.4]) {
    testWidgets('music home, text ×$text', (tester) async {
      for (var i = 0; i < 6; i++) {
        AudioHistory.addRecent(AudioTrack.fromItem('yt', _song(i)));
      }
      AudioHistory.addRecentList(
          'yt', _item('PL1', 'Playlist rock', dir: true));
      final rows = {
        'new': [for (var i = 0; i < 12; i++) _song(i)],
        'albums': [
          for (var i = 0; i < 6; i++)
            _item('MPRE$i', 'Album con un titolo lungo $i',
                dir: true, x: {'kind': 'album', 'plot': 'Artista $i'})
        ],
        'genres': [
          for (var i = 0; i < 9; i++)
            _item('GENRE:$i', 'Genere $i',
                dir: true, x: {'kind': 'genre', 'color': 'a0${i}040'})
        ],
      };
      final blocs = {for (final id in rows.keys) id: _Row(repo, rows[id]!)};
      await show(
          tester,
          Scaffold(
            body: AudioHome(
              plugin: PluginInfo(pluginId: 'yt', name: 'Musica', capabilities: [
                'music'
              ], catalogs: [
                CatalogDef(id: 'new', name: 'Novità', type: 'music'),
                CatalogDef(id: 'albums', name: 'Album', type: 'music'),
                CatalogDef(id: 'genres', name: 'Generi', type: 'music'),
              ]),
              blocs: blocs,
              onRefresh: () async {},
            ),
          ),
          text: text);
      expect(find.text('Brani che ti piacciono'), findsOneWidget);
      expect(find.text('Playlist rock'), findsOneWidget);
      expect(find.text('Fatti per te'), findsOneWidget);
      await shot(tester, 'home_$text');
      await tester.drag(find.byType(ListView).first, const Offset(0, -640));
      await tester.pump(const Duration(milliseconds: 300));
      await shot(tester, 'home2_$text');
      expect(tester.takeException(), isNull);
      for (final b in blocs.values) {
        b.close();
      }
    });

    testWidgets('player, scrolled down too, text ×$text', (tester) async {
      c.queue.set(
          [for (var i = 0; i < 3; i++) AudioTrack.fromItem('yt', _song(i))]);
      await show(tester, const NowPlayingScreen(), text: text);
      await shot(tester, 'player_$text');
      expect(find.byTooltip('Dispositivi'), findsOneWidget);
      await tester.drag(find.byTooltip('Casuale'), const Offset(0, -500));
      await tester.pump(const Duration(milliseconds: 600));
      await shot(tester, 'player2_$text');
      expect(find.text('Artista famoso'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('artist, text ×$text', (tester) async {
      await show(
          tester,
          const ArtistScreen(
              pluginId: 'yt', artistId: 'UC1', name: 'Artista famoso'),
          text: text);
      expect(find.text('Popolari'), findsOneWidget);
      await shot(tester, 'artist_$text');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Album'), findsWidgets);
      await shot(tester, 'artist2_$text');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('album, with the mini player', (tester) async {
    c.queue.set([AudioTrack.fromItem('yt', _song(1))]);
    await show(
        tester,
        AudioCollectionScreen(
            pluginId: 'yt',
            item: _item('MPRE1', 'Un album',
                dir: true, x: {'kind': 'album', 'plot': 'Artista 1'})),
        text: 1);
    expect(find.text('Canzone numero 0'), findsOneWidget);
    await shot(tester, 'album');
    expect(tester.takeException(), isNull);
  });

  testWidgets('own playlist: made, renamed list, emptied, deleted',
      (tester) async {
    final p = await playlists.create('yt', 'Le mie',
        [for (var i = 0; i < 3; i++) AudioTrack.fromItem('yt', _song(i))]);
    await show(tester, AudioCollectionScreen.own('yt', p!.id), text: 1);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(3));
    await shot(tester, 'own');
    expect(
        await playlists.add(p, AudioTrack.fromItem('yt', _song(1))), isFalse);
    // Not a title of the list, nor of the film grid.
    expect(MyList.instance.items, isEmpty);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    expect(await playlists.delete(p), isTrue);
    expect(repo.lists, isEmpty);
    expect(playlists.all('yt'), isEmpty);
  });

  testWidgets('a song and its album, same title: tiles and search say which',
      (tester) async {
    final song = _item('v', 'Un gol', x: {'kind': 'song', 'artist': 'Banda'});
    final album = _item('MPREx', 'Un gol',
        dir: true, x: {'kind': 'album', 'plot': 'Album • Banda • 2024'});
    AudioHistory.addRecent(AudioTrack.fromItem('yt', song));
    AudioHistory.addRecentList('yt', album);
    await show(
        tester,
        Scaffold(
          body: AudioHome(
            plugin: PluginInfo(
                pluginId: 'yt', name: 'Musica', capabilities: ['music']),
            blocs: const {},
            onRefresh: () async {},
          ),
        ),
        text: 1.4);
    expect(find.text('Brano · Banda'), findsOneWidget);
    expect(find.text('Album · Banda · 2024'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await show(
        tester,
        Scaffold(
          body: CustomScrollView(slivers: [
            AudioSearchResults(pluginId: 'yt', items: [song, album])
          ]),
        ));
    expect(find.text('Brano · Banda'), findsOneWidget);
    expect(find.text('Album · Banda · 2024'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long press takes a tile out of the ones played last',
      (tester) async {
    AudioHistory.addRecent(AudioTrack.fromItem('yt', _song(1)));
    AudioHistory.addRecentList('yt', _item('PL1', 'Playlist rock', dir: true));
    await show(
        tester,
        Scaffold(
          body: AudioHome(
            plugin: PluginInfo(
                pluginId: 'yt', name: 'Musica', capabilities: ['music']),
            blocs: const {},
            onRefresh: () async {},
          ),
        ));
    const forget = 'Rimuovi dagli ascoltati di recente';
    Future<void> menu(Finder tile) async {
      // TapGuard goes by the real clock.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 360)));
      await tester.longPress(tile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }

    Future<void> remove(Finder tile) async {
      await menu(tile);
      await tester.scrollUntilVisible(find.text(forget), 100,
          scrollable: find.byType(Scrollable).last);
      await tester.tap(find.text(forget));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }

    await menu(find.text('Brani che ti piacciono'));
    expect(find.text(forget), findsNothing);
    await tester.tapAt(const Offset(200, 20));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    await remove(find.text('Playlist rock'));
    expect(AudioHistory.recentLists('yt'), isEmpty);
    expect(AudioHistory.recent('yt'), hasLength(1));
    await remove(find.text(_song(1).title).first);
    expect(AudioHistory.recent('yt'), isEmpty);
    expect(find.text('Fatti per te'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 360)));
  });

  testWidgets('a song played moves its tile, without reloading the covers',
      (tester) async {
    for (var i = 0; i < 4; i++) {
      AudioHistory.addRecent(AudioTrack.fromItem('ytmusic', _song(i)));
    }
    await show(
        tester,
        Scaffold(
            body: AudioHome(
                plugin:
                    PluginInfo(pluginId: 'ytmusic', capabilities: ['music']),
                blocs: const {},
                onRefresh: () async {})));
    await tester.pump();
    final tile = find.byKey(const ValueKey('s0'));
    final before = tester.element(tile);
    final at = tester.getTopLeft(tile);
    AudioHistory.addRecent(AudioTrack.fromItem('ytmusic', _song(0)));
    await tester.pump();
    expect(tester.getTopLeft(tile), isNot(at));
    expect(tester.element(tile), same(before));
  });

  testWidgets('the fade of the tint leaves the page alone', (tester) async {
    var built = 0;
    final child = Builder(builder: (_) {
      built++;
      return const SizedBox();
    });
    Widget page(String url) => MaterialApp(
        home: CoverTint(
            url: url,
            builder: (_, tint, child) => ColoredBox(color: tint, child: child),
            child: child));
    await tester.pumpWidget(page(''));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(built, 1);
  });

  testWidgets('library', (tester) async {
    await playlists.create('yt', 'Le mie');
    await MyList.instance.toggle(MyList.itemFrom('yt', _song(1)));
    await MyList.instance.toggle(MyList.itemFrom('yt',
        _item('MPRE1', 'Album salvato', dir: true, x: {'kind': 'album'})));
    await show(tester, const Scaffold(body: AudioLibrary(pluginId: 'yt')),
        text: 1);
    expect(find.text('Album salvato'), findsOneWidget);
    // A liked song is in "Brani che ti piacciono", not a row of its own.
    expect(find.text('Canzone numero 1'), findsNothing);
    await shot(tester, 'library');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Album'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Le mie'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('add to playlist from the track menu', (tester) async {
    final p = await playlists.create('yt', 'Le mie');
    final t = AudioTrack.fromItem('yt', _song(2));
    await show(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showTrackSheet(context, t),
                    child: const Text('menu')))));
    await tester.tap(find.text('menu'));
    await tester.pumpAndSettle();
    await shot(tester, 'sheet');
    await tester.tap(find.text('Aggiungi a una playlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Le mie'));
    await tester.pumpAndSettle();
    expect(repo.lists[p!.id]!.items.single.id, 's2');
    expect(playlists.find(p.id)!.count, 1);
    expect(tester.takeException(), isNull);
  });

  test('playlists: changes reach the server, a refusal undoes them', () async {
    final songs = [
      for (var i = 0; i < 4; i++) AudioTrack.fromItem('yt', _song(i))
    ];
    final p = (await playlists.create('yt', 'Mia', songs))!;
    final turned = songs.reversed.toList();
    expect(await playlists.change(p, tracks: turned), isTrue);
    expect(repo.lists[p.id]!.items.map((i) => i.id), ['s3', 's2', 's1', 's0']);
    expect(
        await playlists.change(playlists.find(p.id)!, name: 'Nuova'), isTrue);
    expect(repo.lists[p.id]!.items.length, 4);

    // Imported from the dashboard meanwhile: only its summary is known.
    repo.lists['x'] = Playlist(
        id: 'x',
        pluginId: 'yt',
        name: 'Importata',
        items: [_song(7), _song(8)]);
    await playlists.refresh();
    expect(playlists.find('x')!.tracks, isNull);
    expect(await playlists.add(playlists.find('x')!, songs[0]), isTrue);
    expect(playlists.find('x')!.count, 3);
    await playlists.open('x');
    expect(playlists.find('x')!.tracks!.last.subtitle, 'Artista 0');

    repo.playlistError = Exception('no');
    expect(await playlists.delete(playlists.find(p.id)!), isFalse);
    expect(playlists.find(p.id)!.name, 'Nuova');
    expect(await playlists.create('yt', 'Altra'), isNull);

    // Another profile doesn't see them.
    auth.setCredentials('jwt', 'bruno');
    expect(playlists.all('yt'), isEmpty);
  });

  test('playlists: an older server turns them off', () async {
    repo.playlistError = const GrpcError.unimplemented();
    await playlists.refresh();
    expect(playlists.supported, isFalse);
    repo.playlistError = null;
    await playlists.refresh();
    expect(playlists.supported, isTrue);
  });

  test('playlists kept in "La mia lista" by the first builds move over',
      () async {
    MyListItem part(String id, List<int> songs) => MyListItem(
        pluginId: 'yt',
        mediaId: '$kPlaylistPrefix$id',
        title: 'Vecchia',
        mediaType: 'music',
        extra: {
          'tracks': jsonEncode([
            for (final i in songs) AudioTrack.fromItem('yt', _song(i)).toJson()
          ])
        }.entries);
    for (final e in [
      part('a', [1, 2]),
      part('a#1', [3])
    ]) {
      repo.stored[e.mediaId] = e;
    }
    await MyList.instance.refresh();
    await playlists.refresh();
    expect(repo.lists.values.single.items.map((i) => i.id), ['s1', 's2', 's3']);
    expect(repo.stored, isEmpty);
    await playlists.refresh();
    expect(repo.lists.length, 1);
  });

  testWidgets('a playlist deleted from the dashboard', (tester) async {
    await show(tester, const AudioCollectionScreen.own('yt', 'gone'));
    expect(find.text('Questa playlist non c\'è più.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('kinds: capability first, remembered when the catalogs are gone', () {
    PluginKinds.of(PluginInfo(
        pluginId: 'pod', catalogs: [CatalogDef(id: 'a', type: 'podcast')]));
    expect(PluginKinds.of(PluginInfo(pluginId: 'pod')), MediaKind.podcast);
    expect(PluginKinds.of(PluginInfo(pluginId: 'yt', capabilities: ['music'])),
        MediaKind.music);
    PluginKinds.resetForTest(); // a new start reads it back
    expect(PluginKinds.ofId('yt'), MediaKind.music);
    expect(PluginKinds.ofId('film'), MediaKind.standard);
  });

  test('the row of new series episodes stays out of audio plugins', () {
    PluginInfo p(String id, String type) =>
        PluginInfo(pluginId: id, catalogs: [CatalogDef(id: 'a', type: type)]);
    final out = withNewEpisodesRow([p('yt', 'music'), p('film', 'movie')]);
    expect(out.first.catalogs, hasLength(1));
    expect(out.last.catalogs, hasLength(2));
    expect(
        PluginKinds.of(PluginInfo(pluginId: 'old', catalogs: [
          CatalogDef(id: 'a', type: 'music'),
          newEpisodesCatalogDef()
        ])),
        MediaKind.music);
  });

  test('routes: audio goes to the audio pages, the rest is left alone', () {
    PluginKinds.of(PluginInfo(pluginId: 'pod', capabilities: ['podcast']));
    // As "continue watching" launches it, with and without the type.
    expect(AudioRoutes.player('pod', 'e1', {'title': 'x'}), isNotNull);
    expect(AudioRoutes.player('x', 'e1', {'mediaType': 'podcast'}), isNotNull);
    expect(AudioRoutes.player('film', 'm1', {'title': 'x'}), isNull);
    expect(AudioRoutes.player('film', 'l1', {'mediaType': 'live'}), isNull);
    expect(AudioRoutes.details('pod', 'f1', null), isNotNull);
    expect(
        AudioRoutes.details(
            'film', 'm1', CatalogItem(id: 'm1', mediaType: 'movie')),
        isNull);
    expect(AudioRoutes.browse('pod', 'f1', 'P'), isA<AudioCollectionScreen>());
    expect(AudioRoutes.browse('film', 'f1', 'P'), isNull);
  });

  test('full size covers', () {
    expect(
        fullCoverUrl('https://lh3.googleusercontent.com/abc=w226-h226-l90-rj'),
        'https://lh3.googleusercontent.com/abc=w1200-h1200-l90-rj');
    expect(
        fullCoverUrl(
            'https://is1-ssl.mzstatic.com/image/thumb/P/v4/a.jpg/600x600bb.jpg'),
        'https://is1-ssl.mzstatic.com/image/thumb/P/v4/a.jpg/1200x1200bb.jpg');
    expect(fullCoverUrl('https://i.ytimg.com/vi/ID/hqdefault.jpg?sqp=x'),
        'https://i.ytimg.com/vi/ID/maxresdefault.jpg');
    expect(fullCoverUrl('https://a.it/p.jpg'), 'https://a.it/p.jpg');
  });

  test('tint: dark enough for white text, whatever the cover', () {
    for (final px in [Colors.white, Colors.yellow, Colors.black, Colors.red]) {
      expect(tintOf([px]).computeLuminance(), lessThan(.2), reason: '$px');
    }
  });
}

/// A catalog already loaded.
class _Row extends DiscoveryBloc {
  _Row(super.repo, List<CatalogItem> items) {
    // ignore: invalid_use_of_visible_for_testing_member
    emit(DiscoveryLoaded(items));
  }
}
