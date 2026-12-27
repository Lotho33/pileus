import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;

import '../../core/di/injection.dart' show getIt;
import '../../core/grpc/auth_interceptor.dart';
import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/utils/perf_log.dart';
import '../media/data/media_repository.dart';
import '../media/my_list.dart';
import 'audio_history.dart';
import 'audio_track.dart';

class AudioPlaylist {
  final String id;
  final String pluginId;
  final String name;
  final String cover;
  final int count;

  /// null: only the summary is known, see [AudioPlaylists.open].
  final List<AudioTrack>? tracks;

  const AudioPlaylist(this.id, this.pluginId, this.name,
      {this.cover = '', this.count = 0, this.tracks});

  AudioPlaylist _with({String? name, List<AudioTrack>? tracks}) =>
      AudioPlaylist(
        id,
        pluginId,
        name ?? this.name,
        cover: tracks == null
            ? cover
            : tracks
                .map((t) => t.cover)
                .firstWhere((c) => c.isNotEmpty, orElse: () => ''),
        count: tracks?.length ?? count,
        tracks: tracks ?? this.tracks,
      );
}

/// The profile's own playlists, kept by the server: they follow the profile
/// on every device, and the dashboard's imports land among them. Changes show
/// at once and are undone if the server refuses.
class AudioPlaylists extends ChangeNotifier {
  AudioPlaylists._();
  static final instance = AudioPlaylists._();

  List<AudioPlaylist> _lists = const [];
  // The profile _lists belong to.
  String? _owner;
  bool _supported = true;

  /// false: a server from before playlists.
  bool get supported => _supported;

  static MediaRepository get _repo => getIt<MediaRepository>();
  static String? get _profile {
    final id = getIt<AuthInterceptor>().profileId ?? '';
    return id.isEmpty ? null : id;
  }

  List<AudioPlaylist> get _mine =>
      _owner != null && _owner == _profile ? _lists : const [];

  List<AudioPlaylist> all(String pluginId) => [
        for (final p in _mine)
          if (p.pluginId == pluginId) p
      ];

  AudioPlaylist? find(String id) => _mine.where((p) => p.id == id).firstOrNull;

  void _set(String owner, List<AudioPlaylist> lists) {
    _owner = owner;
    _lists = lists;
    notifyListeners();
  }

  /// First in the list, as on the server: the one changed last.
  void _put(String owner, AudioPlaylist p) => _set(owner, [
        p,
        for (final x in _mine)
          if (x.id != p.id) x
      ]);

  /// Asks the server again; a failure keeps what is shown.
  Future<void> refresh() async {
    final profile = _profile;
    if (profile == null) return;
    try {
      final got = await _repo.getPlaylists();
      if (profile != _profile) return;
      _supported = true;
      _set(profile, [
        for (final p in got)
          AudioPlaylist(p.id, p.pluginId, p.name,
              cover: p.coverUrl, count: p.count, tracks: find(p.id)?.tracks)
      ]);
      await _bringOldOnes(profile);
    } catch (e) {
      if (profile != _profile) return; // switched meanwhile
      perf('playlists: load failed: $e');
      if (e is GrpcError && e.code == StatusCode.unimplemented) {
        _supported = false;
        _set(profile, const []);
      }
    }
  }

  /// The playlist with its songs. Throws a [GrpcError]: `notFound` when it
  /// was deleted, here or from the dashboard.
  Future<void> open(String id) async {
    final profile = _profile;
    if (profile == null) return;
    try {
      final p = await _repo.getPlaylist(id);
      if (profile != _profile) return;
      final full = AudioPlaylist(p.id, p.pluginId, p.name,
          cover: p.coverUrl,
          count: p.count,
          tracks: tracksOf(p.pluginId, p.items));
      _set(
          profile,
          find(id) == null
              ? [full, ..._mine]
              : [for (final x in _mine) x.id == id ? full : x]);
    } on GrpcError catch (e) {
      if (e.code == StatusCode.notFound && profile == _profile) {
        _set(profile, [
          for (final x in _mine)
            if (x.id != id) x
        ]);
      }
      rethrow;
    }
  }

  /// null: refused by the server.
  Future<AudioPlaylist?> create(String pluginId, String name,
      [List<AudioTrack> tracks = const []]) async {
    final profile = _profile;
    if (profile == null) return null;
    try {
      final p = await _repo.savePlaylist(Playlist(
          pluginId: pluginId,
          name: name,
          items: tracks.map((t) => t.toItem())));
      final made = AudioPlaylist(p.id, pluginId, p.name)._with(tracks: tracks);
      if (profile == _profile) _put(profile, made);
      return made;
    } catch (e) {
      perf('playlists: create failed: $e');
      return null;
    }
  }

  /// null: refused by the server; false: it was already there.
  Future<bool?> add(AudioPlaylist p, AudioTrack t) async {
    final profile = _profile;
    if (profile == null) return null;
    try {
      final added = await _repo.addToPlaylist(p.id, [t.toItem()]) > 0;
      if (added && profile == _profile) {
        final now = find(p.id) ?? p;
        _put(
            profile,
            now.tracks != null
                ? now._with(tracks: [...now.tracks!, t])
                : AudioPlaylist(now.id, now.pluginId, now.name,
                    cover: now.cover.isEmpty ? t.cover : now.cover,
                    count: now.count + 1));
      }
      return added;
    } catch (e) {
      perf('playlists: add failed: $e');
      return null;
    }
  }

  /// Renames [p], or replaces its songs (order, removal). false: refused.
  Future<bool> change(AudioPlaylist p,
          {String? name, List<AudioTrack>? tracks}) =>
      _try(
          (profile) => _put(profile, p._with(name: name, tracks: tracks)),
          () => _repo.savePlaylist(
              Playlist(
                  id: p.id,
                  name: name ?? '',
                  items: tracks?.map((t) => t.toItem())),
              setItems: tracks != null));

  Future<bool> delete(AudioPlaylist p) => _try(
      (profile) => _set(profile, [
            for (final x in _mine)
              if (x.id != p.id) x
          ]),
      () => _repo.deletePlaylist(p.id));

  Future<bool> _try(
      void Function(String profile) show, Future<void> Function() send) async {
    final profile = _profile;
    if (profile == null) return false;
    final before = _mine;
    show(profile);
    try {
      await send();
      return true;
    } catch (e) {
      perf('playlists: change failed: $e');
      if (profile == _profile) _set(profile, before);
      return false;
    }
  }

  // ── from before the server had playlists ──────────────────────────────────

  bool _bringing = false;

  /// Heads already moved, by profile. The old entries stay in "La mia lista"
  /// while its reload is refused or its removal fails, and moving them again
  /// would make a second copy of the playlist.
  final _moved = <String>{};

  /// 0 for the head, i for `#i`.
  static int _partNumber(MyListItem e) {
    final at = e.mediaId.lastIndexOf('#');
    return at < 0 ? 0 : int.tryParse(e.mediaId.substring(at + 1)) ?? 0;
  }

  /// The first builds with music kept them inside "La mia lista", split in
  /// entries `<prefix><id>`, `<prefix><id>#1`… Each moves to the server and
  /// its entries go away only then.
  Future<void> _bringOldOnes(String profile) async {
    if (_bringing) return;
    _bringing = true;
    try {
      final old = {
        for (final e in MyList.instance.playlistEntries)
          '${e.pluginId}\n${e.mediaId}': e
      };
      if (old.isEmpty) return;
      for (final head in old.values.where((e) => !e.mediaId.contains('#'))) {
        final key = '${head.pluginId}\n${head.mediaId}';
        if (_moved.contains('$profile\n$key')) continue;
        final parts = [
          for (final e in old.entries)
            if (e.key == key || e.key.startsWith('$key#')) e.value
        ]..sort((a, b) => _partNumber(a).compareTo(_partNumber(b)));
        // Each part is read from its own entry, in the order of its `#i`: the
        // numbers may have a gap, and a key rebuilt by counting would read
        // nothing and then drop the entry with its songs.
        final tracks = <AudioTrack>[];
        for (final e in parts) {
          final json = e.extra['tracks'] ?? '[]';
          for (final j in jsonDecode(json) as List) {
            if (AudioTrack.fromJson(head.pluginId, j) case final t?) {
              tracks.add(t);
            }
          }
        }
        if (profile != _profile) return;
        if (await create(head.pluginId, head.title, tracks) == null) return;
        _moved.add('$profile\n$key');
        AudioHistory.forgetList(head.pluginId, head.mediaId);
        for (final e in parts) {
          if (profile != _profile) return;
          await _repo.setInMyList(e, inList: false);
        }
      }
      await MyList.instance.refresh();
    } catch (e) {
      perf('playlists: moving the old ones failed: $e');
    } finally {
      _bringing = false;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _lists = const [];
    _owner = null;
    _supported = true;
    _moved.clear();
  }
}
