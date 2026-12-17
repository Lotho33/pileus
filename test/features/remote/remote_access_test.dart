// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/remote/remote_access.dart';
import 'package:pileus/features/remote/remote_access_dialog.dart';
import 'package:pileus/features/remote/remote_cast.dart';

void main() {
  group('profile rule', () {
    test('an older server (UNSPECIFIED) counts as OPEN', () {
      expect(remoteAccessAllowed(RemoteAccess.REMOTE_ACCESS_UNSPECIFIED), true);
      expect(remoteAccessAllowed(RemoteAccess.REMOTE_ACCESS_OPEN), true);
      expect(remoteAccessAllowed(RemoteAccess.REMOTE_ACCESS_GRANTED), true);
      expect(remoteAccessAllowed(RemoteAccess.REMOTE_ACCESS_LOCKED), false);
      expect(remoteAccessAllowed(RemoteAccess.REMOTE_ACCESS_PENDING), false);
      expect(remoteAccessAllowed(RemoteAccess.REMOTE_ACCESS_DENIED), false);
    });
  });

  group('landscape image', () {
    test('the remote shows the backdrop, the poster as a fallback', () {
      expect(remoteArt(RemotePlayerState(poster: 'p', backdrop: 'b')), 'b');
      expect(remoteArt(RemotePlayerState(poster: 'p')), 'p');
    });

    test('backdrop: episode still, then the backdrop, then the cover', () {
      expect(
          remoteBackdrop(
              episodeThumb: 'still', backdrop: 'b', seriesCoverUrl: 'c'),
          'still');
      expect(
          remoteBackdrop(episodeThumb: '', backdrop: 'b', seriesCoverUrl: 'c'),
          'b');
      expect(
          remoteBackdrop(episodeThumb: '', backdrop: '', seriesCoverUrl: 'c'),
          'c');
    });

    test('a RemotePlay carries the episode still', () {
      final p = RemoteCast.playFor('anime', 'ep2', {
        'poster': 'poster.jpg',
        'episodeIndex': 1,
        'episodeThumbs': ['s1.jpg', 's2.jpg'],
        'seriesCoverUrl': 'cover.jpg',
      });
      expect(p.backdrop, 's2.jpg');
      expect(p.poster, 'poster.jpg');
      final film = RemoteCast.playFor('films', 'f', {
        'poster': 'poster.jpg',
        'backdrop': 'fanart.jpg',
      });
      expect(film.backdrop, 'fanart.jpg');
    });
  });

  group('TV request dialog', () {
    test('message names the phone and its profile', () {
      expect(remoteAccessMessage('Pixel 8', 'Marco'),
          'Pixel 8 (Marco) vuole usare il telecomando');
      expect(remoteAccessMessage('Pixel 8', ''),
          'Pixel 8 vuole usare il telecomando');
      expect(remoteAccessMessage('', ''),
          'Un telefono vuole usare il telecomando');
    });

    Future<bool? Function()> open(WidgetTester tester,
        {Duration timeout = remoteAccessTimeout}) async {
      bool? result;
      var done = false;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<bool>(
                context: context,
                builder: (_) => RemoteAccessDialog(
                    message: 'Pixel (Marco) vuole usare il telecomando',
                    timeout: timeout),
              );
              done = true;
            },
            child: const Text('open'),
          ),
        ),
      ));
      return () => done ? result : throw StateError('still open');
    }

    testWidgets('Rifiuta is focused: OK refuses', (tester) async {
      final result = await open(tester);
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Pixel (Marco) vuole usare il telecomando'),
          findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(result(), false);
    });

    testWidgets('Consenti allows', (tester) async {
      final result = await open(tester);
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Consenti'));
      await tester.pumpAndSettle();
      expect(result(), true);
    });

    testWidgets('closes by itself without an answer', (tester) async {
      final result = await open(tester, timeout: const Duration(seconds: 60));
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 59));
      expect(find.text('Consenti'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('Consenti'), findsNothing);
      expect(result(), null);
    });
  });
}
