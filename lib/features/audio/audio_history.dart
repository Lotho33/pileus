import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/auth_interceptor.dart';
import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import 'audio_track.dart';

/// What this device remembers of listening, per profile *and* per plugin
/// (never shown to another profile; no profile yet → nothing kept): the songs
/// played last, and where each podcast episode was left. The server keeps
/// one resume point per show, enough to go on from another device; the
/// episode list needs one per episode.
class AudioHistory {
  AudioHistory._();

  /// Bumped when the songs or the lists played last change.
  static final changes = ValueNotifier<int>(0);

  static const maxRecent = 30;
  static const maxPositions = 300;

  static String? _key(String kind, String pluginId) {
    try {
      final pid = getIt<AuthInterceptor>().profileId ?? '';
      return pid.isEmpty || pluginId.isEmpty
          ? null
          : 'audio_$kind:$pid:$pluginId';
    } catch (_) {
      return null;
    }
  }

  static SharedPreferences? get _prefs {
    try {
      return getIt<SharedPreferences>();
    } catch (_) {
      return null;
    }
  }

  static Object? _read(String kind, String pluginId) {
    final key = _key(kind, pluginId);
    return _decode(key == null ? null : _prefs?.getString(key));
  }

  static Object? _decode(String? raw) {
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  static void _write(String kind, String pluginId, Object value) {
    final key = _key(kind, pluginId);
    if (key != null) _prefs?.setString(key, jsonEncode(value));
  }

  static List<AudioTrack> recent(String pluginId) {
    final list = _read('recent', pluginId);
    if (list is! List) return const [];
    return [
      for (final j in list)
        if (AudioTrack.fromJson(pluginId, j) case final t?) t
    ];
  }

  static void addRecent(AudioTrack t) {
    final next = [
      t,
      for (final old in recent(t.pluginId))
        if (old.id != t.id) old
    ];
    _write('recent', t.pluginId,
        [for (final x in next.take(maxRecent)) x.toJson()]);
    changes.value++;
  }

  /// Albums, playlists and artists played from, last first.
  static List<CatalogItem> recentLists(String pluginId) {
    final list = _read('lists', pluginId);
    if (list is! List) return const [];
    return [
      for (final j in list)
        if (j is Map && j['id'] is String && j['title'] is String)
          CatalogItem(
            id: j['id'] as String,
            title: j['title'] as String,
            posterUrl: '${j['cover'] ?? ''}',
            mediaType: 'music',
            isDir: true,
            extra: {
              'kind': '${j['kind'] ?? ''}',
              'plot': '${j['plot'] ?? ''}',
            }.entries,
          )
    ];
  }

  static void addRecentList(String pluginId, CatalogItem i) {
    final next = [
      i,
      for (final old in recentLists(pluginId))
        if (old.id != i.id) old
    ];
    _write('lists', pluginId, [
      for (final x in next.take(12))
        {
          'id': x.id,
          'title': x.title,
          'cover': x.posterUrl,
          'kind': x.extra['kind'] ?? '',
          'plot': x.extra['plot'] ?? '',
        }
    ]);
    changes.value++;
  }

  static void forgetList(String pluginId, String id) {
    final left = recentLists(pluginId).where((i) => i.id != id).toList();
    _write('lists', pluginId, const []);
    changes.value++;
    for (final i in left.reversed) {
      addRecentList(pluginId, i);
    }
  }

  // id → [position, duration, when] (seconds, seconds, epoch milliseconds),
  // oldest write first. Rows written before the hour was kept have two.
  static Map<String, dynamic> _positions(String pluginId) {
    final m = _read('positions', pluginId);
    return m is Map<String, dynamic> ? m : {};
  }

  // The resume points of one plugin for one profile, already decoded: the
  // track lists ask for them once per row on every rebuild, and reading the
  // store per row meant a full jsonDecode of up to maxPositions episodes to
  // look up a single key. The row's text is kept beside the decoded map, so
  // a row replaced behind our back is still seen; the key carries the
  // profile, so a switch never serves another profile's map. The map handed
  // out is shared: read it, never write to it.
  static final Map<String, (String?, Map<String, EpisodeProgress>)>
      _positionsMemo = {};

  static Map<String, EpisodeProgress> positions(String pluginId) {
    final key = _key('positions', pluginId);
    final raw = key == null ? null : _prefs?.getString(key);
    final memo = key == null ? null : _positionsMemo[key];
    if (memo != null && memo.$1 == raw) return memo.$2;
    final m = _decode(raw);
    final src = m is Map<String, dynamic> ? m : const <String, dynamic>{};
    final out = {
      for (final e in src.entries)
        if (e.value case [final int p, final int d, ...final rest])
          e.key: EpisodeProgress(
              Duration(seconds: p),
              Duration(seconds: d),
              rest.firstOrNull is int
                  ? DateTime.fromMillisecondsSinceEpoch(rest.first as int)
                  : null)
    };
    if (key != null) _positionsMemo[key] = (raw, out);
    return out;
  }

  static void savePosition(AudioTrack t, Duration position, Duration duration,
      {DateTime? savedAt}) {
    final m = _positions(t.pluginId)..remove(t.id);
    m[t.id] = [
      position.inSeconds,
      duration.inSeconds,
      (savedAt ?? DateTime.now()).millisecondsSinceEpoch,
    ];
    while (m.length > maxPositions) {
      m.remove(m.keys.first);
    }
    _write('positions', t.pluginId, m);
  }
}

class EpisodeProgress {
  final Duration position;
  final Duration duration;

  /// When this point was written; null when not known.
  final DateTime? savedAt;

  const EpisodeProgress(this.position, this.duration, [this.savedAt]);

  double get fraction => duration > Duration.zero
      ? (position.inSeconds / duration.inSeconds).clamp(0.0, 1.0)
      : 0;

  /// The credits don't count: from here on it's been listened to.
  bool get done => fraction >= kEpisodeDone;
}

const kEpisodeDone = 0.95;
