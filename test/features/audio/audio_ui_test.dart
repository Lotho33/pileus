// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/utils/media_type.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/mini_player.dart';
import 'package:pileus/features/audio/presentation/now_playing_screen.dart';
import 'package:pileus/features/audio/presentation/track_tile.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:shared_preferences/shared_preferences.dart';

const song = AudioTrack(
    pluginId: 'yt',
    id: 's1',
    title: 'Un titolo molto lungo che non sta su una riga sola di telefono',
    subtitle: 'Un artista dal nome lunghissimo, con altri due ospiti',
    duration: Duration(seconds: 246));
const episode = AudioTrack(
    pluginId: 'pod',
    id: 'e1',
    title: 'La puntata del 23 dicembre, con un titolo lungo come capita',
    subtitle: 'Il podcast',
    mediaType: 'podcast',
    showId: 'f1',
    airDate: '2024-12-23',
    duration: Duration(seconds: 6448));

void main() {
  final c = AudioController.instance;
  final auth = AuthInterceptor();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    auth.setCredentials('jwt', 'anna');
    getIt.registerSingleton<AuthInterceptor>(auth);
  });
  tearDown(() => c.queue.clear());

  // A small phone with large text: where rows overflow first.
  Future<void> show(WidgetTester tester, Widget w) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.4)),
        child: child!,
      ),
      home: w,
    ));
    await tester.pump();
  }

  testWidgets('mini player: nothing without audio, the song with it',
      (tester) async {
    await show(tester, const WithMiniPlayer(child: Text('pagina')));
    expect(find.byType(PlayPauseButton), findsNothing);
    c.queue.set([song]);
    c.cancelSleep(); // notifies
    await tester.pump();
    expect(find.text(song.title), findsOneWidget);
    expect(find.byTooltip('Successivo'), findsOneWidget);
    expect(find.text('pagina'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full page of a song', (tester) async {
    c.queue.set([song, song]);
    await show(tester, const NowPlayingScreen());
    for (final tip in [
      'Casuale',
      'Precedente',
      'Successivo',
      'Testo',
      'Coda'
    ]) {
      expect(find.byTooltip(tip), findsOneWidget, reason: tip);
    }
    expect(find.text('4:06'), findsOneWidget);
    await tester.tap(find.byTooltip('Coda'));
    await tester.pumpAndSettle();
    expect(find.text('Prossimi'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full page of an episode', (tester) async {
    c.queue.set([episode]);
    await show(tester, const NowPlayingScreen());
    expect(find.byTooltip('Indietro di 15 secondi'), findsOneWidget);
    expect(find.byTooltip('Avanti di 30 secondi'), findsOneWidget);
    expect(find.byTooltip('Testo'), findsNothing);
    expect(find.text('1×'), findsOneWidget);
    expect(find.text('1:47:28'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('episode row: date, what is left, listened', (tester) async {
    await show(
        tester,
        const Scaffold(
          body: Column(children: [
            TrackTile(track: episode),
            TrackTile(
                track: episode,
                progress: EpisodeProgress(
                    Duration(minutes: 47), Duration(minutes: 107))),
            TrackTile(
                track: episode,
                progress: EpisodeProgress(
                    Duration(minutes: 106), Duration(minutes: 107))),
          ]),
        ));
    expect(find.text('23 dic 2024 · 1 h 48 min'), findsOneWidget);
    expect(find.text('23 dic 2024 · Restano 1 h'), findsOneWidget);
    expect(find.text('23 dic 2024 · Ascoltato'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('history: per profile and per plugin', () {
    AudioHistory.addRecent(song);
    AudioHistory.addRecent(song);
    AudioHistory.savePosition(
        episode, const Duration(seconds: 90), const Duration(seconds: 6448));
    expect(AudioHistory.recent('yt').single.title, song.title);
    expect(AudioHistory.recent('pod'), isEmpty);
    expect(AudioHistory.positions('pod')['e1']!.position.inSeconds, 90);
    auth.setCredentials('jwt', 'bruno');
    expect(AudioHistory.recent('yt'), isEmpty);
    expect(AudioHistory.positions('pod'), isEmpty);
    auth.clear();
    AudioHistory.addRecent(song);
    expect(AudioHistory.recent('yt'), isEmpty);
  });

  test('kind of a plugin, from its catalogs', () {
    PluginInfo p(List<String> types) =>
        PluginInfo(catalogs: [for (final t in types) CatalogDef(type: t)]);
    expect(PluginKinds.of(p(['music', 'music'])), MediaKind.music);
    expect(PluginKinds.of(p(['podcast'])), MediaKind.podcast);
    expect(PluginKinds.of(p(['movie', 'music'])), MediaKind.standard);
    expect(PluginKinds.of(p(['live'])), MediaKind.standard);
    expect(PluginKinds.of(p([])), MediaKind.standard);
  });

  test('track from a card, and back', () {
    final show = CatalogItem(id: 'f1', title: 'Il podcast', posterUrl: 'u');
    final t = AudioTrack.fromItem(
        'pod',
        CatalogItem(
            id: 'e1',
            title: 'Uno',
            mediaType: 'podcast',
            extra: {'duration': '61', 'air_date': '2026-12-23', 'plot': 'note'}
                .entries),
        show: show);
    expect(t.subtitle, 'Il podcast');
    expect(t.cover, 'u');
    expect(t.showId, 'f1');
    expect(t.notes, 'note');
    final again = AudioTrack.fromItem('pod', t.toItem());
    expect(again.toJson(), t.toJson());
    expect(formatEpisodeDate(t.airDate, now: DateTime(2026, 12, 26)), '23 dic');
  });

  test('a saved album or show still opens its list', () {
    final item =
        CatalogItem(id: 'f1', title: 'P', mediaType: 'podcast', isDir: true);
    expect(MyList.toCatalogItem(MyList.itemFrom('pod', item)).isDir, isTrue);
    expect(MyList.toCatalogItem(MyList.itemFrom('yt', song.toItem())).isDir,
        isFalse);
  });
}
