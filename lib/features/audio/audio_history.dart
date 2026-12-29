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

  // What was last made of a stored text: the lists ask on every rebuild, the
  // episode rows once each, and reading 300 positions takes a while.
  static final _made = <String, (String, Object)>{};
  static T _once<T extends Object>(
      String kind, String pluginId, T none, T Function(Object? json) make) {
    final key = _key(kind, pluginId);
    final raw = key == null ? null : _prefs?.getString(key);
    if (raw == null) return none;
    if (_made[key] case (final r, final T v) when r == raw) return v;
    final v = make(_read(kind, pluginId));
    _made[key!] = (raw, v);
    return v;
  }

  static List<AudioTrack> recent(String pluginId) => _once(
      'recent',
      pluginId,
      const [],
      (list) => List.unmodifiable([
            if (list is List)
              for (final j in list)
                if (AudioTrack.fromJson(pluginId, j) case final t?) t
          ]));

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

  /// Out of the songs played last; where an episode was left stays.
  static void forgetRecent(AudioTrack t) {
    _write('recent', t.pluginId, [
      for (final x in recent(t.pluginId))
        if (x.id != t.id) x.toJson()
    ]);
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
  // The history stays in memory: the heartbeat saves one row every 15 s, and
  // a save used to read back and re-encode all 300 rows to change one of them.
  static final _history = <String, _Rows>{};

  /// How far apart two store writes of the same unfinished episode may be.
  /// A write covers the whole history, so a point reached while a podcast
  /// plays waits here instead of going to the store every 15 s; the server
  /// gets it every 15 s all the same.
  static const saveGap = Duration(seconds: 60);

  /// Per key, when the store last took one of its rows.
  static final _saved = <String, int>{};

  static _Rows _rows(String pluginId) {
    final key = _key('positions', pluginId);
    if (key == null) return _Rows(null, const {});
    final text = _prefs?.getString(key);
    final rows = _history[key];
    if (rows != null && rows.text == text) return rows;
    // Written outside AudioHistory: take what the store has.
    _saved.remove(key);
    final m = _decode(text);
    return _history[key] =
        _Rows(text, m is Map<String, dynamic> ? m : <String, dynamic>{});
  }

  static Map<String, EpisodeProgress> positions(String pluginId) {
    final rows = _rows(pluginId);
    return rows.progress ??= Map.unmodifiable({
      for (final e in rows.map.entries)
        if (e.value case [final int p, final int d, ...final rest])
          e.key: EpisodeProgress(
              Duration(seconds: p),
              Duration(seconds: d),
              rest.firstOrNull is int
                  ? DateTime.fromMillisecondsSinceEpoch(rest.first as int)
                  : null)
    });
  }

  static void savePosition(AudioTrack t, Duration position, Duration duration,
      {DateTime? savedAt}) {
    final key = _key('positions', t.pluginId);
    if (key == null) return;
    final rows = _rows(t.pluginId);
    final when = (savedAt ?? DateTime.now()).millisecondsSinceEpoch;
    final m = rows.map;
    m.remove(t.id);
    m[t.id] = [
      position.inSeconds,
      duration.inSeconds,
      when,
    ];
    while (m.length > maxPositions) {
      m.remove(m.keys.first);
    }
    rows.progress = null;
    // Half an episode doesn't need the store every 15 s. One heard to the end
    // does: that's a state, not a tick.
    final last = _saved[key];
    if (EpisodeProgress(position, duration).done ||
        last == null ||
        when < last ||
        when - last >= saveGap.inMilliseconds) {
      _writePositions(key, rows, when);
    }
  }

  static void forgetPosition(AudioTrack t) {
    final key = _key('positions', t.pluginId);
    if (key == null) return;
    final rows = _rows(t.pluginId);
    rows.map.remove(t.id);
    rows.progress = null;
    _writePositions(key, rows, DateTime.now().millisecondsSinceEpoch);
  }

  static void _writePositions(String key, _Rows rows, int when) {
    final text = jsonEncode(rows.map);
    rows.text = text;
    _saved[key] = when;
    _prefs?.setString(key, text);
  }
}

/// One plugin's position history: the rows, the text they were read from or
/// last written as (so a row changed behind AudioHistory's back is still
/// seen), and the progress map built from them.
class _Rows {
  _Rows(this.text, this.map);

  String? text;
  final Map<String, dynamic> map;

  /// Dropped when a row changes, so the list of episodes is built again.
  Map<String, EpisodeProgress>? progress;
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
