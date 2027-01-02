// La cornice del computer: la barra di ascolto sotto ogni pagina tranne il
// lettore dei film, la coda o il testo di lato, la barra spaziatrice.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/desktop/audio/desktop_audio_frame.dart';
import 'package:pileus/desktop/audio/desktop_player_bar.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/now_playing_screen.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

AudioTrack _song(int i) => AudioTrack(
    pluginId: 'yt',
    id: 's$i',
    title: 'Un titolo molto lungo che nella barra non ci sta tutto, numero $i',
    subtitle: 'Un artista dal nome lunghissimo, con altri due ospiti',
    duration: const Duration(seconds: 246));
const _episode = AudioTrack(
    pluginId: 'pod',
    id: 'e1',
    title: 'La puntata',
    subtitle: 'Il podcast',
    mediaType: 'podcast',
    showId: 'f1',
    duration: Duration(seconds: 6448));

class _Repo extends Fake implements MediaRepository {
  @override
  void releasePlayback() {}
}

void main() {
  final c = AudioController.instance;
  final ui = DesktopAudioUi.instance;
  var presses = 0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    getIt.registerSingleton<MediaRepository>(_Repo());
    ui.setInAudio(true);
    presses = 0;
  });
  tearDown(() {
    c.queue.clear();
    ui.setInAudio(false);
  });

  Future<GoRouter> show(WidgetTester tester, {double width = 1440}) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(initialLocation: '/home', routes: [
      ShellRoute(
          builder: (_, state, child) =>
              DesktopAudioFrame(path: state.uri.path, child: child),
          routes: [
            GoRoute(
                path: '/home',
                builder: (_, __) => Scaffold(
                        body: Column(children: [
                      const TextField(),
                      TextButton(
                          onPressed: () => presses++,
                          child: const Text('pulsante')),
                    ]))),
            GoRoute(
                path: '/player/:id',
                builder: (_, __) => const Scaffold(body: Text('film'))),
          ]),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pump();
    return router;
  }

  Future<void> play(WidgetTester tester, List<AudioTrack> tracks) async {
    c.queue.set(tracks);
    c.cancelSleep(); // notifies
    await tester.pump();
    await tester.pump();
  }

  testWidgets('niente barra senza un brano, né sopra un film', (tester) async {
    final router = await show(tester);
    expect(find.byType(DesktopPlayerBar), findsNothing);

    await play(tester, [_song(1), _song(2)]);
    expect(find.byType(DesktopPlayerBar), findsOneWidget);
    expect(find.byType(QueueList), findsOneWidget);

    router.push('/player/x');
    await tester.pumpAndSettle();
    expect(find.text('film'), findsOneWidget);
    expect(find.byType(DesktopPlayerBar), findsNothing);
    expect(find.byType(QueueList), findsNothing);
    router.pop();
    await tester.pumpAndSettle();
    expect(find.byType(DesktopPlayerBar), findsOneWidget);
  });

  testWidgets('coda e testo si danno il cambio, la pagina resta quella',
      (tester) async {
    await show(tester);
    await tester.enterText(find.byType(TextField), 'scritto');
    await play(tester, [_song(1), _song(2)]);
    await tester.tap(find.byTooltip('Testo'));
    await tester.pump();
    expect(find.byType(LyricsView), findsOneWidget);
    expect(find.byType(QueueList), findsNothing);
    await tester.tap(find.byTooltip('Coda'));
    await tester.pump();
    expect(find.byType(QueueList), findsOneWidget);
    expect(find.text('scritto'), findsOneWidget);
    // Out of the music it isn't there until asked for.
    ui.setInAudio(false);
    await tester.pump();
    expect(find.byType(QueueList), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final width in [800.0, 950.0, 1200.0]) {
    testWidgets('finestra di $width: tutto ci sta, la coda sta sopra la pagina',
        (tester) async {
      await show(tester, width: width);
      await play(tester, [_song(1), _song(2)]);
      expect(tester.takeException(), isNull);
      expect(find.byType(QueueList), findsNothing);
      final page = tester.getSize(find.byType(TextField));
      await tester.tap(find.byTooltip('Coda'));
      await tester.pump();
      expect(find.byType(QueueList), findsOneWidget);
      expect(tester.getSize(find.byType(TextField)), page);
      await tester.tap(find.byTooltip('Chiudi il pannello'));
      await tester.pump();
      expect(find.byType(QueueList), findsNothing);

      await play(tester, [_episode]);
      expect(find.byTooltip('Avanti di 30 secondi'), findsOneWidget);
      expect(find.byTooltip('Testo'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (width, track) in [
    (880.0, _song(1)),
    (880.0, _episode),
    (1160.0, _song(1)),
    (1440.0, _episode),
  ]) {
    testWidgets('$width, ${track.mediaType}: la X in fondo chiude tutto',
        (tester) async {
      await show(tester, width: width);
      final button = Focus.of(tester.element(find.text('pulsante')));
      button.requestFocus();
      await play(tester, [track, _song(2)]);
      if (find.byType(QueueList).evaluate().isEmpty) {
        await tester.tap(find.byTooltip('Coda'));
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
      final x = tester.getRect(find.byTooltip('Chiudi'));
      expect(x.right, inInclusiveRange(width - 20, width));
      // The queue's own is over the page, not over this one.
      await tester.tap(find.byTooltip('Chiudi'));
      await tester.pumpAndSettle();
      expect(c.active, isFalse);
      expect(c.queue.entries, isEmpty);
      expect(find.byType(DesktopPlayerBar), findsNothing);
      expect(find.byType(QueueList), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await tester.pump();
      expect(c.active || c.playing || c.loading, isFalse);
      expect(presses, 0);

      // The next song brings it back.
      await play(tester, [_song(3)]);
      expect(find.byType(DesktopPlayerBar), findsOneWidget);
    });
  }

  testWidgets('il cuore è il primo delle icone a destra, non accanto al titolo',
      (tester) async {
    await show(tester, width: 880);
    await play(tester, [_song(1)]);
    final heart = tester.getRect(find.byTooltip('Aggiungi ai preferiti'));
    expect(heart.left,
        greaterThan(tester.getRect(find.byTooltip('Ripeti: no')).right));
    expect(heart.right,
        lessThanOrEqualTo(tester.getRect(find.byTooltip('Testo')).left));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'la barra spaziatrice è del brano, non del pulsante né di chi '
      'scrive', (tester) async {
    await show(tester);
    Future<void> space() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
    }

    final button = Focus.of(tester.element(find.text('pulsante')));
    button.requestFocus();
    await tester.pump();
    await space();
    expect(presses, 1, reason: 'senza un brano è della pagina');

    // Nowhere to play from here: what was asked for shows in the error.
    c.recover = () async => false;
    c.recoverPause = Duration.zero;
    await play(tester, [_song(1)]);
    expect(c.playing || c.loading || c.error != null, isFalse);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await space();
    expect(c.playing || c.loading || c.error != null, isFalse,
        reason: 'scrivendo è uno spazio');

    button.requestFocus();
    await tester.pump();
    await space();
    expect(presses, 1);
    expect(c.playing || c.loading || c.error != null, isTrue);
    await tester.pump(const Duration(minutes: 5));
  });
}
