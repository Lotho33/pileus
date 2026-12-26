import 'package:better_player_plus/src/asms/better_player_asms_audio_track.dart';
import 'package:better_player_plus/src/asms/better_player_asms_data_holder.dart';
import 'package:better_player_plus/src/asms/better_player_asms_subtitle.dart';
import 'package:better_player_plus/src/asms/better_player_asms_subtitle_segment.dart';
import 'package:better_player_plus/src/asms/better_player_asms_track.dart';
import 'package:better_player_plus/src/asms/better_player_asms_utils.dart';
import 'package:better_player_plus/src/core/better_player_utils.dart';
import 'package:better_player_plus/src/hls/hls_parser/hls_master_playlist.dart';
import 'package:better_player_plus/src/hls/hls_parser/hls_media_playlist.dart';
import 'package:better_player_plus/src/hls/hls_parser/hls_playlist_parser.dart';
import 'package:better_player_plus/src/hls/hls_parser/playlist.dart';
import 'package:better_player_plus/src/hls/hls_parser/rendition.dart';
import 'package:better_player_plus/src/hls/hls_parser/segment.dart';
import 'package:better_player_plus/src/hls/hls_parser/util.dart';

///HLS helper class
sealed class BetterPlayerHlsUtils {
  BetterPlayerHlsUtils._();

  static Future<BetterPlayerAsmsDataHolder> parse(String data, String masterPlaylistUrl) async {
    List<BetterPlayerAsmsTrack> tracks = [];
    List<BetterPlayerAsmsSubtitle> subtitles = [];
    List<BetterPlayerAsmsAudioTrack> audios = [];
    try {
      // PILEUS PATCH: the master playlist used to be parsed three times (once per
      // helper) and every subtitle playlist was downloaded one after another, so
      // opening a multi-language stream cost N round trips before tracks, audio
      // tracks and the settings panel entries became available, even with
      // subtitles switched off.
      final HlsPlaylist parsedPlaylist = await _parseMaster(data, masterPlaylistUrl);
      if (parsedPlaylist is HlsMasterPlaylist) {
        tracks = _tracks(parsedPlaylist);
        audios = _audios(parsedPlaylist);
        subtitles = await _parseSubtitleRenditions(parsedPlaylist);
      }
    } on Exception catch (exception) {
      BetterPlayerUtils.log('Exception on hls parse: $exception');
    }
    return BetterPlayerAsmsDataHolder(tracks: tracks, audios: audios, subtitles: subtitles);
  }

  static Future<HlsPlaylist> _parseMaster(String data, String masterPlaylistUrl) =>
      HlsPlaylistParser.create().parseString(Uri.parse(masterPlaylistUrl), data);

  static Future<List<BetterPlayerAsmsTrack>> parseTracks(String data, String masterPlaylistUrl) async {
    try {
      return _tracks(await _parseMaster(data, masterPlaylistUrl));
    } on Exception catch (exception) {
      BetterPlayerUtils.log('Exception on parseSubtitles: $exception');
    }
    return [];
  }

  static List<BetterPlayerAsmsTrack> _tracks(HlsPlaylist parsedPlaylist) {
    final List<BetterPlayerAsmsTrack> tracks = [];
    if (parsedPlaylist is HlsMasterPlaylist) {
      for (final variant in parsedPlaylist.variants) {
        tracks.add(
          BetterPlayerAsmsTrack(
            variant.format.id ?? '',
            variant.format.width,
            variant.format.height,
            variant.format.bitrate,
            variant.format.frameRate?.toInt() ?? 0,
            variant.format.codecs ?? '',
            variant.format.containerMimeType ?? '',
          ),
        );
      }
    }

    if (tracks.isNotEmpty) {
      tracks.insert(0, BetterPlayerAsmsTrack.defaultTrack());
    }
    return tracks;
  }

  ///Parse subtitles from provided m3u8 url
  static Future<List<BetterPlayerAsmsSubtitle>> parseSubtitles(String data, String masterPlaylistUrl) async {
    try {
      final parsedPlaylist = await _parseMaster(data, masterPlaylistUrl);

      if (parsedPlaylist is HlsMasterPlaylist) {
        return await _parseSubtitleRenditions(parsedPlaylist);
      }
    } on Exception catch (exception) {
      BetterPlayerUtils.log('Exception on parseSubtitles: $exception');
    }

    return [];
  }

  ///Download the subtitle playlists of [parsedPlaylist] all at once instead of one
  ///round trip at a time; the renditions keep their master-playlist order.
  static Future<List<BetterPlayerAsmsSubtitle>> _parseSubtitleRenditions(HlsMasterPlaylist parsedPlaylist) async {
    final List<BetterPlayerAsmsSubtitle?> fetched = await Future.wait(
      parsedPlaylist.subtitles.map(_parseSubtitlesPlaylist),
    );
    return fetched.whereType<BetterPlayerAsmsSubtitle>().toList();
  }

  ///Parse HLS subtitles playlist. If subtitles are segmented (more than 1
  ///segment is present in playlist), then setup subtitles as segmented.
  ///Segmented subtitles are loading with JIT policy, when video is playing
  ///to prevent massive load od video start. Segmented subtitles will have
  ///filled segments list which contains start, end and url of subtitles based
  ///on time in playlist.
  static Future<BetterPlayerAsmsSubtitle?> _parseSubtitlesPlaylist(Rendition rendition) async {
    try {
      final HlsPlaylistParser hlsPlaylistParser = HlsPlaylistParser.create();
      final subtitleData = await BetterPlayerAsmsUtils.getDataFromUrl(rendition.url.toString());
      if (subtitleData == null) {
        return null;
      }

      final parsedSubtitle = await hlsPlaylistParser.parseString(rendition.url, subtitleData);
      final hlsMediaPlaylist = parsedSubtitle as HlsMediaPlaylist;
      final hlsSubtitlesUrls = <String>[];

      final List<BetterPlayerAsmsSubtitleSegment> asmsSegments = [];
      final bool isSegmented = hlsMediaPlaylist.segments.length > 1;
      int microSecondsFromStart = 0;
      // PILEUS PATCH: the base URL of the subtitle playlist was rebuilt by splitting
      // rendition.url for every single segment of every track.
      final Uri playlistUri = Uri.parse(rendition.url.toString());
      for (final Segment segment in hlsMediaPlaylist.segments) {
        final String segmentUrl = segment.url!;
        final String realUrl = segmentUrl.startsWith('http') ? segmentUrl : playlistUri.resolve(segmentUrl).toString();
        hlsSubtitlesUrls.add(realUrl);

        if (isSegmented) {
          final int nextMicroSecondsFromStart = microSecondsFromStart + segment.durationUs!;
          microSecondsFromStart = nextMicroSecondsFromStart;
          asmsSegments.add(
            BetterPlayerAsmsSubtitleSegment(
              Duration(microseconds: microSecondsFromStart),
              Duration(microseconds: nextMicroSecondsFromStart),
              realUrl,
            ),
          );
        }
      }

      int targetDuration = 0;
      if (parsedSubtitle.targetDurationUs != null) {
        targetDuration = parsedSubtitle.targetDurationUs! ~/ 1000;
      }

      bool isDefault = false;
      bool isForced = false;

      if (rendition.format.selectionFlags != null) {
        isDefault = Util.checkBitPositionIsSet(rendition.format.selectionFlags!, Util.selectionFlagDefault);
        isForced = Util.checkBitPositionIsSet(rendition.format.selectionFlags!, Util.selectionFlagForced);
      }

      return BetterPlayerAsmsSubtitle(
        name: rendition.format.label,
        language: rendition.format.language,
        url: rendition.url.toString(),
        realUrls: hlsSubtitlesUrls,
        isSegmented: isSegmented,
        segmentsTime: targetDuration,
        segments: asmsSegments,
        mimeType: rendition.format.containerMimeType,
        isDefault: isDefault,
        isForced: isForced,
      );
    } on Exception catch (exception) {
      BetterPlayerUtils.log('Failed to process subtitles playlist: $exception');
      return null;
    }
  }

  static Future<List<BetterPlayerAsmsAudioTrack>> parseLanguages(String data, String masterPlaylistUrl) async {
    return _audios(await _parseMaster(data, masterPlaylistUrl));
  }

  static List<BetterPlayerAsmsAudioTrack> _audios(HlsPlaylist parsedPlaylist) {
    final List<BetterPlayerAsmsAudioTrack> audios = [];
    if (parsedPlaylist is HlsMasterPlaylist) {
      for (int index = 0; index < parsedPlaylist.audios.length; index++) {
        final Rendition audio = parsedPlaylist.audios[index];
        audios.add(
          BetterPlayerAsmsAudioTrack(
            id: index,
            label: audio.name,
            language: audio.format.language,
            url: audio.url.toString(),
            mimeType: audio.format.containerMimeType,
            isDefault: Util.checkBitPositionIsSet(audio.format.selectionFlags!, Util.selectionFlagDefault),
          ),
        );
      }
    }

    return audios;
  }
}
