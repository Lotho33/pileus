import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/di/injection.dart';
import '../../core/utils/perf_log.dart';
import '../media/data/media_repository.dart';
import 'audio_track.dart';

class LyricLine {
  /// null: the lyrics carry no timing.
  final Duration? at;
  final String text;
  const LyricLine(this.at, this.text);
}

class Lyrics {
  final List<LyricLine> lines;
  const Lyrics(this.lines);

  bool get synced => lines.isNotEmpty && lines.first.at != null;

  /// The line being sung at [position], -1 before the first.
  int lineAt(Duration position) {
    if (!synced) return -1;
    var lo = 0, hi = lines.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (lines[mid].at! <= position) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo - 1;
  }
}

final _stamp = RegExp(r'\[(\d+):(\d{1,2})(?:[.:](\d{1,3}))?\]');

/// LRC ("[01:23.45] testo", several stamps per line allowed) or plain text.
/// null when there is nothing to show.
Lyrics? parseLyrics(String text) {
  final timed = <LyricLine>[];
  final plain = <LyricLine>[];
  for (final raw in const LineSplitter().convert(text)) {
    final stamps = _stamp.allMatches(raw).toList();
    final words = raw.replaceAll(_stamp, '').trim();
    if (stamps.isEmpty) {
      // "[ar:…]" and the like: file tags, not words.
      if (!RegExp(r'^\[[a-z]+:.*\]$').hasMatch(words)) {
        plain.add(LyricLine(null, words));
      }
      continue;
    }
    for (final m in stamps) {
      timed.add(LyricLine(
          Duration(
              minutes: int.parse(m.group(1)!),
              seconds: int.parse(m.group(2)!),
              milliseconds: int.parse((m.group(3) ?? '0').padRight(3, '0'))),
          words));
    }
  }
  if (timed.isNotEmpty) {
    timed.sort((a, b) => a.at!.compareTo(b.at!));
    return Lyrics(timed);
  }
  while (plain.isNotEmpty && plain.last.text.isEmpty) {
    plain.removeLast();
  }
  return plain.isEmpty ? null : Lyrics(plain);
}

/// What a `lyrics_url` answers: LRC/plain text, one JSON entry, or a list of
/// them (LRCLIB's search: `syncedLyrics`, `plainLyrics`, `duration`). In a
/// list, timed lyrics count only for a version as long as the one playing —
/// those of a live take would run out of step.
Lyrics? lyricsFromBody(String body, Duration duration) {
  Object? json;
  try {
    json = jsonDecode(body);
  } catch (_) {
    return parseLyrics(body);
  }
  final entries = [
    for (final e in json is List ? json : [json])
      if (e is Map) e
  ];
  double offBy(Map e) {
    final d = e['duration'];
    if (d is! num || duration <= Duration.zero) return 0;
    return (d - duration.inSeconds).abs().toDouble();
  }

  entries.sort((a, b) => offBy(a).compareTo(offBy(b)));
  for (final e in entries) {
    final t = e['syncedLyrics'];
    if (t is String && t.trim().isNotEmpty && offBy(e) <= 3) {
      return parseLyrics(t);
    }
  }
  for (final e in entries) {
    final t = e['plainLyrics'];
    if (t is String && t.trim().isNotEmpty) return parseLyrics(t);
  }
  return null;
}

final _cache = <String, Future<Lyrics?>>{};

/// The lyrics of [track], null when the plugin has none for it. A failure is
/// not kept: opening the lyrics again tries again.
Future<Lyrics?> fetchLyrics(AudioTrack track, Duration duration) {
  final key = '${track.pluginId}/${track.id}';
  if (_cache.length > 40) _cache.remove(_cache.keys.first);
  return _cache[key] ??= _fetch(track, duration)
    ..catchError((Object e) {
      perf('lyrics: $e');
      _cache.remove(key);
      return null;
    });
}

Future<Lyrics?> _fetch(AudioTrack track, Duration duration) async {
  final d = await getIt<MediaRepository>().getDetails(track.pluginId, track.id);
  final url = Uri.tryParse(d.hasMusic() ? d.music.lyricsUrl : '');
  if (url == null || !url.isScheme('https') && !url.isScheme('http')) {
    return null;
  }
  final r = await http.get(url).timeout(const Duration(seconds: 12));
  if (r.statusCode == 404) return null;
  if (r.statusCode != 200) throw 'status ${r.statusCode}';
  return lyricsFromBody(utf8.decode(r.bodyBytes, allowMalformed: true),
      duration > Duration.zero ? duration : track.duration);
}
