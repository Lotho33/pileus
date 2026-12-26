import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/audio/lyrics.dart';

void main() {
  test('LRC: stamps, tags, several stamps on a line, order', () {
    final l = parseLyrics('[ar:Tizio]\n[00:12.50]Prima\n[00:20]\n'
        '[01:02.345][00:05.1]Ritornello')!;
    expect(l.synced, isTrue);
    expect([for (final x in l.lines) x.text],
        ['Ritornello', 'Prima', '', 'Ritornello']);
    expect(l.lines[0].at, const Duration(seconds: 5, milliseconds: 100));
    expect(l.lines[3].at,
        const Duration(minutes: 1, seconds: 2, milliseconds: 345));
    expect(l.lineAt(Duration.zero), -1);
    expect(l.lineAt(const Duration(seconds: 13)), 1);
    expect(l.lineAt(const Duration(minutes: 5)), 3);
  });

  test('plain text keeps its blank lines, empty text is no lyrics', () {
    final l = parseLyrics('Uno\n\nDue\n\n')!;
    expect(l.synced, isFalse);
    expect(l.lines.length, 3);
    expect(l.lineAt(const Duration(seconds: 10)), -1);
    expect(parseLyrics(' \n\n'), isNull);
  });

  group('LRCLIB list', () {
    final body = jsonEncode([
      {'duration': 300.0, 'syncedLyrics': '[00:01]live', 'plainLyrics': 'live'},
      {'duration': 245.0, 'syncedLyrics': '[00:01]disco', 'plainLyrics': 'x'},
    ]);
    test('the version as long as the song', () {
      final l = lyricsFromBody(body, const Duration(seconds: 246))!;
      expect(l.lines.single.text, 'disco');
      expect(l.synced, isTrue);
    });
    test('none as long: words without timing', () {
      final l = lyricsFromBody(body, const Duration(seconds: 200))!;
      expect(l.synced, isFalse);
      expect(l.lines.single.text, 'x');
    });
    test('nothing found', () {
      expect(lyricsFromBody('[]', Duration.zero), isNull);
      expect(lyricsFromBody('{"plainLyrics":null}', Duration.zero), isNull);
    });
  });

  test('a plain LRC answer', () {
    expect(lyricsFromBody('[00:01]ciao', Duration.zero)!.synced, isTrue);
  });
}
