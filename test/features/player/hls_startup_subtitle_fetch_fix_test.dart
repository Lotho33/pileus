// Regression probe for HLS startup on Android: BetterPlayerHlsUtils parsed the
// master playlist once per helper and downloaded every subtitle rendition one
// after the other, so a multi-language stream held tracks/subtitles/panel
// entries for N round trips even with subtitles switched off.
import 'dart:io';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter_test/flutter_test.dart';

const int _subtitleCount = 8;
const int _segmentsPerPlaylist = 3;
const Duration _playlistLag = Duration(milliseconds: 60);

String _masterPlaylist() {
  final lines = <String>[
    '#EXTM3U',
    '#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=1280x720,CODECS="avc1.640028"',
    'video.m3u8',
  ];
  for (var index = 0; index < _subtitleCount; index++) {
    lines.add(
      '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Track $index",'
      'LANGUAGE="en",DEFAULT=NO,AUTOSELECT=YES,FORCED=NO,URI="sub$index.m3u8"',
    );
  }
  return '${lines.join('\n')}\n';
}

String _subtitlePlaylist(String path) {
  final lines = <String>[
    '#EXTM3U',
    '#EXT-X-VERSION:3',
    '#EXT-X-TARGETDURATION:5'
  ];
  for (var index = 0; index < _segmentsPerPlaylist; index++) {
    lines
      ..add('#EXTINF:5.000,')
      ..add('${path.split('/').last.replaceAll('.m3u8', '')}-$index.vtt');
  }
  lines.add('#EXT-X-ENDLIST');
  return '${lines.join('\n')}\n';
}

void main() {
  test(
      'subtitle playlists are fetched in parallel, not one round trip at a time',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    var inFlight = 0;
    var maxInFlight = 0;
    final requested = <String>[];
    server.listen((HttpRequest request) async {
      final String path = request.uri.path;
      final bool isSubtitle = path.endsWith('.m3u8');
      if (isSubtitle) {
        requested.add(path);
        inFlight++;
        if (inFlight > maxInFlight) {
          maxInFlight = inFlight;
        }
        await Future<void>.delayed(_playlistLag);
        request.response.write(_subtitlePlaylist(path));
      } else {
        request.response.write(_masterPlaylist());
      }
      await request.response.close();
      if (isSubtitle) {
        inFlight--;
      }
    });

    final String baseUrl = 'http://127.0.0.1:${server.port}';
    final Stopwatch stopwatch = Stopwatch()..start();
    final BetterPlayerAsmsDataHolder holder = await BetterPlayerAsmsUtils.parse(
        _masterPlaylist(), '$baseUrl/master.m3u8');
    stopwatch.stop();

    final List<BetterPlayerAsmsSubtitle> subtitles =
        holder.subtitles ?? <BetterPlayerAsmsSubtitle>[];
    expect(subtitles.length, _subtitleCount,
        reason:
            'every subtitle rendition of the master playlist must be parsed');
    expect(requested.length, _subtitleCount);
    expect(maxInFlight, greaterThan(1),
        reason: 'subtitle playlists must not be downloaded one after another '
            '($_subtitleCount sequential round trips block startup)');
    expect(stopwatch.elapsedMilliseconds,
        lessThan(_playlistLag.inMilliseconds * _subtitleCount ~/ 2),
        reason: 'startup must not scale with N round trips');

    // Segment URLs are resolved against the subtitle playlist, not the master.
    expect(subtitles.first.realUrls, <String>[
      for (var index = 0; index < _segmentsPerPlaylist; index++)
        '$baseUrl/sub0-$index.vtt',
    ]);

    await server.close(force: true);
  });
}
