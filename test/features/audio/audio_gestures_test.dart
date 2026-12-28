import 'dart:io';
import 'dart:ui' as ui;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/motion.dart';
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/audio_collection_screen.dart';
import 'package:pileus/features/audio/presentation/audio_library.dart';
import 'package:pileus/features/audio/presentation/artist_screen.dart';
import 'package:pileus/features/audio/presentation/episode.dart';
import 'package:pileus/features/audio/presentation/mini_player.dart';
import 'package:pileus/features/audio/presentation/now_playing_screen.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _notes = 'Di che cosa si parla oggi. 00:00 Apertura 04:30 Le notizie '
    '12:05 L\'ospite 38:40 Saluti';

CatalogItem _song(int i, {bool album = false}) => CatalogItem(
    id: 's$i',
    title: 'Canzone numero $i',
    mediaType: 'music',
    extra: {
      'kind': 'song',
      'artist': 'Artista $i',
      'artist_id': 'UC$i',
      'radio_id': 'R$i',
      'duration': '200',
      if (album) ...{'album': 'Disco $i', 'album_id': 'MPRE$i'},
    }.entries);

CatalogItem _episode(int i) => CatalogItem(
    id: 'e$i',
    title: 'Puntata $i, con un titolo lungo come capita spesso ai podcast',
    mediaType: 'podcast',
    extra: {
      'show_title': 'Il podcast',
      'duration': '2820',
      'air_date': '2024-12-${10 + i}',
      'plot': _notes,
    }.entries);

class _Repo extends MediaRepository {
  _Repo(super.prefs, super.auth);
  final deleted = <String>[];

  @override
  Future<BrowseResponse> browse(String pluginId, String parentId, String c,
      {bool cache = false}) async {
    if (parentId == 'f1') {
      return BrowseResponse(items: [for (var i = 0; i < 4; i++) _episode(i)]);
    }
    // A radio starts from its own song, and says its album.
    if (parentId.startsWith('R')) {
      final i = int.parse(parentId.substring(1));
      return BrowseResponse(items: [_song(i, album: i != 9), _song(50)]);
    }
    return BrowseResponse(
        items: [for (var i = 0; i < 12; i++) _song(i, album: true)]);
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(item: CatalogItem(id: mediaId, title: 'Dal server'));

  @override
  Future<List<MyListItem>> getMyList() async => const [];
  @override
  Future<void> setInMyList(MyListItem item, {required bool inList}) async {}
  @override
  Future<List<Playlist>> getPlaylists() async => const [];
  @override
  void releasePlayback() {}
  @override
  Future<bool> deleteProgress(
      {required String providerID,
      required String playableID,
      bool queueOffline = true}) async {
    deleted.add(playableID);
    return true;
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
    getIt.registerSingleton<MediaRepository>(repo = _Repo(prefs, auth));
    PluginKinds.resetForTest();
    await MyList.instance.refresh();
  });
  tearDown(() => c.queue.clear());

  Future<void> show(WidgetTester tester, Widget w, {double text = 1}) async {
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
    await tester.pumpAndSettle();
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

  // TapGuard goes by the real clock.
  Future<void> rest(WidgetTester tester) => tester
      .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 380)));

  List<String> ids() => [for (final e in c.queue.entries) e.track.id];
  void playing(List<CatalogItem> items) =>
      c.queue.set([for (final i in items) AudioTrack.fromItem('yt', i)]);

  Widget results() => Scaffold(
          body: CustomScrollView(slivers: [
        AudioSearchResults(
            pluginId: 'yt', items: [for (var i = 0; i < 6; i++) _song(i)])
      ]));

  testWidgets(
      'search: a song dragged to the right is queued once, and taken back',
      (tester) async {
    playing([_song(20), _song(21)]);
    await show(tester, results());
    final row = find.text('Canzone numero 2');
    final at = tester.getTopLeft(row);
    // Not far enough: nothing.
    await tester.drag(row, const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(ids(), ['s20', 's21']);
    final g = await tester.startGesture(tester.getCenter(row));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(24, 0));
    }
    await tester.pump(const Duration(milliseconds: 200));
    await shot(tester, 'swipe');
    await g.up();
    await tester.pumpAndSettle();
    expect(ids(), ['s20', 's2', 's21']);
    expect(tester.getTopLeft(row), at);
    // Not twice, and nothing towards the left.
    await tester.drag(row, const Offset(150, 0));
    await tester.pumpAndSettle();
    expect(find.text('È già in coda'), findsOneWidget);
    await tester.drag(find.text('Canzone numero 3'), const Offset(-150, 0));
    await tester.pumpAndSettle();
    expect(ids(), ['s20', 's2', 's21']);
    await tester.drag(find.text('Canzone numero 3'), const Offset(150, 0));
    await tester.pumpAndSettle();
    expect(ids(), ['s20', 's2', 's3', 's21']);
    await tester.tap(find.text('Annulla'));
    await tester.pumpAndSettle();
    expect(ids(), ['s20', 's2', 's21']);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 5));
  });

  Future<void> openPlayer(WidgetTester tester) async {
    await show(tester, const WithMiniPlayer(child: Text('pagina')));
    await rest(tester);
    await tester.tap(find.text('Canzone numero ${c.track!.id.substring(1)}'));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    await rest(tester);
  }

  testWidgets('player: the title opens the album, known or not',
      (tester) async {
    // From a search: only the radio knows the album.
    playing([_song(1), _song(2)]);
    await openPlayer(tester);
    await tester.tap(find.text('Canzone numero 1').last);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<AudioCollectionScreen>(find.byType(AudioCollectionScreen))
            .item!
            .id,
        'MPRE1');
    // It took the player's place: back is the page of before.
    expect(find.byType(NowPlayingScreen), findsNothing);
    await shot(tester, 'album');
    // From the album to its artist.
    await rest(tester);
    await tester.tap(find.widgetWithText(InkWell, 'Artista 1').first);
    await tester.pumpAndSettle();
    expect(find.byType(ArtistScreen), findsOneWidget);
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .popUntil((r) => r.isFirst);
    await tester.pumpAndSettle();
    expect(find.text('pagina'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('player: a song without an album says so', (tester) async {
    playing([_song(9)]);
    await openPlayer(tester);
    await tester.tap(find.text('Canzone numero 9').last);
    await tester.pumpAndSettle();
    expect(find.text('Album non disponibile per questo brano'), findsOneWidget);
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('player: follows the finger down, stays or closes',
      (tester) async {
    playing([_song(1), _song(2)]);
    await openPlayer(tester);
    final top = find.byTooltip('Chiudi');
    final y = tester.getTopLeft(top).dy;
    var g = await tester.startGesture(const Offset(180, 200));
    for (var i = 0; i < 5; i++) {
      await g.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.getTopLeft(top).dy, greaterThan(y + 50));
    expect(find.text('pagina'), findsOneWidget); // seen behind it
    await tester.pump(const Duration(milliseconds: 300));
    await g.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(top).dy, y);
    g = await tester.startGesture(const Offset(180, 200));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(0, 60));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(find.byType(NowPlayingScreen), findsNothing);
    expect(c.active, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mini player: up opens, sideways only with another song',
      (tester) async {
    playing([_song(1)]);
    await show(tester, const WithMiniPlayer(child: Text('pagina')));
    await rest(tester);
    await tester.drag(find.text('Canzone numero 1'), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(find.text('Canzone numero 1'), findsOneWidget);
    await tester.fling(
        find.text('Canzone numero 1'), const Offset(0, -80), 900);
    await tester.pumpAndSettle();
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('mini player: pulled down', () {
    final page = find.byKey(const ValueKey('page'));
    double room(WidgetTester t) => t.getSize(find.byType(MiniPlayer)).height;

    Future<double> open(WidgetTester tester) async {
      playing([_song(1), _song(2)]);
      await show(tester,
          const WithMiniPlayer(child: SizedBox.expand(key: ValueKey('page'))));
      await rest(tester);
      return room(tester);
    }

    // Finger down on the card and [by] px further, past the slop.
    Future<TestGesture> pull(WidgetTester tester, double by) async {
      final g = await tester
          .startGesture(tester.getCenter(find.text('Canzone numero 1')));
      await g.moveBy(const Offset(0, 20));
      await g.moveBy(Offset(0, by));
      await tester.pump();
      return g;
    }

    testWidgets('the page fills the room it leaves, under the finger',
        (tester) async {
      final full = await open(tester);
      final top = tester.getTopLeft(find.text('Canzone numero 1')).dy;
      final g = await pull(tester, 10);
      final a = room(tester);
      expect(a, lessThan(full));
      await g.moveBy(const Offset(0, 15));
      await tester.pump();
      expect(room(tester), moreOrLessEquals(a - 15));
      expect(tester.getSize(page).height, 720 - room(tester));
      expect(tester.getTopLeft(find.text('Canzone numero 1')).dy,
          moreOrLessEquals(top + full - room(tester)));
      // Let go before the threshold: back in place, never past it.
      await tester.pump(const Duration(milliseconds: 300));
      await g.up();
      var last = room(tester);
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(room(tester), inInclusiveRange(last - .01, full));
        last = room(tester);
      }
      expect(room(tester), full);
      expect(c.active, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closes in one go, and the music at once', (tester) async {
      final full = await open(tester);
      final g = await pull(tester, 45);
      await tester.pump(const Duration(milliseconds: 300));
      var last = room(tester);
      expect(last, lessThan(full));
      await g.up();
      expect(c.active, isFalse);
      var frames = 0;
      while (room(tester) > 0) {
        await tester.pump(const Duration(milliseconds: 8));
        expect(room(tester), lessThanOrEqualTo(last));
        expect(tester.getSize(page).height, 720 - room(tester));
        last = room(tester);
        expect(++frames, lessThan(40));
      }
      await tester.pumpAndSettle();
      expect(find.text('Canzone numero 1'), findsNothing);
      expect(room(tester), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a fast finger closes it sooner', (tester) async {
      Future<int> frames(double speed) async {
        await tester.pumpWidget(const SizedBox());
        await open(tester);
        await tester.fling(
            find.text('Canzone numero 1'), const Offset(0, 50), speed);
        expect(c.active, isFalse);
        var n = 0;
        while (room(tester) > 0 && n < 100) {
          await tester.pump(const Duration(milliseconds: 8));
          n++;
        }
        await tester.pumpAndSettle();
        return n;
      }

      final slow = await frames(450);
      expect(await frames(2500), lessThan(slow));
    });

    testWidgets('a song started while it goes away brings it back',
        (tester) async {
      final full = await open(tester);
      final g = await pull(tester, 45);
      await tester.pump(const Duration(milliseconds: 300));
      await g.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final low = room(tester);
      expect(low, inExclusiveRange(0, full));
      playing([_song(5)]);
      c.notifyListeners();
      await tester.pump();
      expect(room(tester), moreOrLessEquals(low, epsilon: 1));
      expect(find.text('Canzone numero 5'), findsOneWidget);
      expect(find.text('Canzone numero 1'), findsNothing);
      await tester.pumpAndSettle();
      expect(room(tester), full);
      // And it closes again.
      await tester.fling(
          find.text('Canzone numero 5'), const Offset(0, 50), 900);
      await tester.pumpAndSettle();
      expect(room(tester), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no animations: it follows the finger, then is gone',
        (tester) async {
      final full = await open(tester);
      uiAnimations = false;
      addTearDown(() => uiAnimations = true);
      final g = await pull(tester, 45);
      expect(room(tester), inExclusiveRange(0, full));
      await tester.pump(const Duration(milliseconds: 300));
      await g.up();
      await tester.pump();
      expect(room(tester), 0);
      expect(find.text('Canzone numero 1'), findsNothing);
    });
  });

  testWidgets('queue: by hand first, emptied on its own', (tester) async {
    playing([for (var i = 0; i < 4; i++) _song(i)]);
    c.addToQueue([AudioTrack.fromItem('yt', _song(30))]);
    await show(tester, const NowPlayingScreen());
    await tester.tap(find.byTooltip('Coda'));
    await tester.pumpAndSettle();
    await shot(tester, 'queue');
    expect(find.text('In coda'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Canzone numero 30')).dy,
        lessThan(tester.getTopLeft(find.text('Canzone numero 1')).dy));
    await tester.tap(find.text('Svuota'));
    await tester.pumpAndSettle();
    expect(ids(), ['s0', 's1', 's2', 's3']);
    expect(find.text('In coda'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('album: ⋮ and a long press offer more than the heart',
      (tester) async {
    playing([_song(20)]);
    await show(
        tester,
        Scaffold(
          body: AudioListRow(
              pluginId: 'yt',
              caption: '',
              item: CatalogItem(
                  id: 'MPRE1',
                  title: 'Un album',
                  mediaType: 'music',
                  isDir: true,
                  extra: {'kind': 'album'}.entries)),
        ));
    await rest(tester);
    await tester.longPress(find.text('Un album'));
    await tester.pumpAndSettle();
    await shot(tester, 'list_sheet');
    expect(MyList.instance.items, isEmpty);
    await tester.tap(find.text('Aggiungi alla coda'));
    await tester.pumpAndSettle();
    expect(ids(), ['s20', for (var i = 0; i < 12; i++) 's$i']);
    expect(find.text('12 brani aggiunti alla coda'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  final show_ = CatalogItem(
      id: 'f1', title: 'Il podcast', mediaType: 'podcast', isDir: true);

  for (final text in [1.0, 1.4]) {
    testWidgets('podcast ×$text: filter, order, an episode\'s page',
        (tester) async {
      final e = [
        for (var i = 0; i < 4; i++)
          AudioTrack.fromItem('pod', _episode(i), show: show_)
      ];
      AudioHistory.savePosition(
          e[1], const Duration(minutes: 20), e[1].duration);
      await show(tester, AudioCollectionScreen(pluginId: 'pod', item: show_),
          text: text);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -380));
      await tester.pumpAndSettle();
      await shot(tester, 'podcast_$text');
      expect(find.textContaining('Restano 27 min'), findsOneWidget);
      // Listened to, it leaves the ones to hear.
      c.markListened(e[0], true);
      await tester.pumpAndSettle();
      expect(repo.deleted, ['e0']);
      await tester.ensureVisible(find.text('Da ascoltare'));
      await tester.tap(find.text('Da ascoltare'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Puntata 0'), findsNothing);
      await tester.tap(find.text('Più recenti'));
      await tester.pumpAndSettle();
      final last = find.textContaining('Puntata 3');
      expect(last, findsOneWidget);
      await rest(tester);
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(find.byType(EpisodeScreen), findsOneWidget);
      await shot(tester, 'episode_$text');
      expect(tester.takeException(), isNull);
    });
  }

  test('chapters: several times in order, not an hour in a sentence', () {
    const long = Duration(minutes: 47);
    expect([for (final x in chaptersIn(_notes, long)) x.$2.inSeconds],
        [0, 270, 725, 2320]);
    expect(chaptersIn('In onda alle 21:30.', long), isEmpty);
    expect(chaptersIn('Dalle 21:30 alle 20:15', Duration.zero), isEmpty);
    expect(chaptersIn('00:00 a 99:10 b', long), isEmpty);
    expect(
        chaptersIn('00:00 a 1:02:03 b', Duration.zero).last.$2.inSeconds, 3723);
  });
}
