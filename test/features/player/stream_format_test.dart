import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/engine/stream_format.dart';
import 'package:pileus/features/player/models/playback_args.dart';

void main() {
  group('StreamFormat.fromContainer', () {
    test('a download container means progressive', () {
      expect(StreamFormat.fromContainer('mkv'), StreamFormat.progressive);
      expect(StreamFormat.fromContainer(' MP4 '), StreamFormat.progressive);
    });

    test('hls / m3u8 stay HLS', () {
      expect(StreamFormat.fromContainer('m3u8'), StreamFormat.hls);
      expect(StreamFormat.fromContainer('HLS'), StreamFormat.hls);
    });

    test('unknown (older server) falls back to guessing from the URL', () {
      expect(StreamFormat.fromContainer(''), StreamFormat.auto);
      expect(StreamFormat.fromContainer(null), StreamFormat.auto);
    });
  });

  group('PlaybackArgs.directUrlFormat', () {
    PlaybackArgs args(Map<String, dynamic> extra) =>
        PlaybackArgs.fromExtra(extra, pluginId: 'p', mediaId: 'm');

    test('download extra → progressive, even with an extension-less URL', () {
      final a = args({
        'directUrl': 'https://srv/downloads/file?sig=x',
        'directUrlContainer': 'mkv',
      });
      expect(a.directUrlFormat, StreamFormat.progressive);
    });

    test('survives copyWith (episode/retry paths rebuild the args)', () {
      final a = args({
        'directUrl': 'https://srv/downloads/file.mkv?sig=x',
        'directUrlContainer': 'mkv',
      }).copyWith(seekTo: 120);
      expect(a.directUrlFormat, StreamFormat.progressive);
      expect(a.seekTo, 120);
    });

    test('no container → auto', () {
      expect(args({'directUrl': 'https://srv/x'}).directUrlFormat,
          StreamFormat.auto);
    });
  });

  group('StreamFormat.forAudio', () {
    const song = 'https://x.googlevideo.com/videoplayback?itag=251&mime=audio';
    test('an extension-less song link is a plain file, not HLS', () {
      expect(StreamFormat.auto.forAudio(song), StreamFormat.progressive);
    });
    test('an HLS link stays HLS', () {
      expect(StreamFormat.auto.forAudio('https://x/a.m3u8?t=1'),
          StreamFormat.hls);
    });
    test('a known format wins', () {
      expect(StreamFormat.hls.forAudio(song), StreamFormat.hls);
    });
  });

  group('audio args', () {
    PlaybackArgs args(Map<String, dynamic> extra) =>
        PlaybackArgs.fromExtra(extra, pluginId: 'p', mediaId: 'm');

    test('a song: audio, artist as subtitle, no Continue Watching', () {
      final a = args({'mediaType': 'music', 'title': 'T', 'artist': 'A'})
          .copyWith(seekTo: 5)
          .withSeriesMeta(showTitle: 'S');
      expect(a.isAudio, isTrue);
      expect(a.keepsProgress, isFalse);
      expect(a.artist, 'A');
      expect(a.subtitle, 'A');
    });

    test('a podcast: audio, but resumable', () {
      final a = args({'mediaType': 'podcast', 'showTitle': 'S'});
      expect(a.isAudio, isTrue);
      expect(a.keepsProgress, isTrue);
      expect(a.subtitle, 'S');
    });

    test('video is unchanged', () {
      final a = args({'mediaType': 'movie'});
      expect(a.isAudio, isFalse);
      expect(a.keepsProgress, isTrue);
    });
  });
}
