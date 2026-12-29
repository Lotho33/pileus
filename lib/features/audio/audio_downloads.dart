import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/auth_interceptor.dart';
import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/grpc/grpc_errors.dart' show grpcMessage;
import '../../core/utils/image_sizing.dart' show posterSrc;
import '../../core/utils/perf_log.dart';
import '../downloads/device/device_downloads.dart';
import '../downloads/device/device_files.dart';
import '../media/data/media_repository.dart';
import '../media/plugin_kinds.dart';
import '../player/source_preference.dart' show choosePlaySource;
import 'audio_track.dart';

enum AudioDownloadState { none, waiting, ready, failed }

class _Entry {
  final AudioTrack track;

  /// The server's download; '' until it was asked for.
  String downloadId;
  bool failed;

  /// Why it failed, in the server's words; '' when it said nothing.
  String error;

  /// Which request it came with: the last one is listed first, each in the
  /// order of its album or playlist.
  final int batch;
  int tries = 0, refusals = 0;
  _Entry(this.track,
      {this.downloadId = '',
      this.failed = false,
      this.error = '',
      this.batch = 0});
}

/// Songs and episodes kept on this device. One tap does both halves of a
/// download — the server prepares the file, then it is copied here — and the
/// player takes the copy before asking the server for anything.
///
/// What was asked for is kept per profile and per plugin, so it goes on
/// after a restart and can be listed with no server.
class AudioDownloads extends ChangeNotifier {
  AudioDownloads._() {
    DeviceDownloads.instance.copies.addListener(_onCopies);
  }
  static final AudioDownloads instance = AudioDownloads._();

  @visibleForTesting
  Duration pollEvery = const Duration(seconds: 5);

  /// How many are asked for in one call: a long playlist goes in pieces.
  static const _batch = 20;

  String? _profile;
  final _entries = <String, _Entry>{};
  Map<String, String> _files = const {};
  Timer? _timer;
  bool _sending = false, _polling = false;
  // Polls to let go by after the server didn't answer, more each time.
  int _skip = 0, _errors = 0;

  static String _k(String pluginId, String id) => '$pluginId\u0000$id';
  static SharedPreferences? get _prefs =>
      getIt.isRegistered<SharedPreferences>()
          ? getIt<SharedPreferences>()
          : null;
  static String _prefix(String profile) => 'audio_downloads:$profile:';

  /// Whether [pluginId] offers it, on a device that can keep files.
  bool supported(String pluginId) =>
      DeviceDownloads.instance.supported && PluginKinds.canDownload(pluginId);

  void _load() {
    final pid = getIt.isRegistered<AuthInterceptor>()
        ? getIt<AuthInterceptor>().profileId ?? ''
        : '';
    if (pid == _profile) return;
    _profile = pid;
    _entries.clear();
    _timer?.cancel();
    _timer = null;
    final prefs = _prefs;
    if (pid.isEmpty || prefs == null) {
      _files = const {};
      return;
    }
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_prefix(pid))) continue;
      final plugin = key.substring(_prefix(pid).length);
      try {
        for (final j in jsonDecode(prefs.getString(key) ?? '[]') as List) {
          final t = AudioTrack.fromJson(plugin, j);
          if (t == null) continue;
          _entries[_k(plugin, t.id)] = _Entry(t,
              downloadId: '${j['dl'] ?? ''}',
              failed: j['failed'] == true,
              error: '${j['why'] ?? ''}',
              batch: j['n'] is int ? j['n'] as int : 0);
        }
      } catch (_) {}
    }
    _readFiles();
    scheduleMicrotask(_keepCovers);
    // What a closed app left halfway goes on.
    if (_waiting.isNotEmpty) scheduleMicrotask(_go);
  }

  void _save(String pluginId) {
    final pid = _profile;
    if (pid == null || pid.isEmpty) return;
    _prefs?.setString(
        '${_prefix(pid)}$pluginId',
        jsonEncode([
          for (final e in _entries.values)
            if (e.track.pluginId == pluginId)
              {
                ...e.track.toJson(),
                'dl': e.downloadId,
                'n': e.batch,
                if (e.failed) 'failed': true,
                if (e.failed && e.error.isNotEmpty) 'why': e.error,
              }
        ]));
  }

  // Read once per copy that comes or goes, not for each row of a list.
  void _readFiles() {
    final prefs = _prefs;
    if (prefs == null) return;
    _files = {
      for (final r in DeviceDownloads.instance.localCopies())
        _k(r.pluginId, r.mediaId): r.localPath
    };
  }

  void _onCopies() {
    if (_profile == null) return;
    _readFiles();
    notifyListeners();
    unawaited(_keepCovers());
  }

  // ── covers ────────────────────────────────────────────────────────────────

  /// Where the cover of [t] goes: beside its file, one for a whole album.
  String? _coverPath(AudioTrack t) {
    final file = _files[_k(t.pluginId, t.id)];
    if (file == null || t.cover.isEmpty) return null;
    // FNV-1a: the same name at every run, which String.hashCode isn't
    // promised to give.
    var h = 0x811c9dc5;
    for (final c in t.cover.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    final dir = file.substring(0, file.lastIndexOf(RegExp(r'[/\\]')) + 1);
    return '${dir}cover_${h.toRadixString(16)}_${t.cover.length}';
  }

  /// This device's copy of the cover of a downloaded [t], for the
  /// notification, the lock screen and the car: they can't show what is only
  /// on the server when there is no network.
  String? coverFor(AudioTrack t) {
    _load();
    final path = _coverPath(t);
    return path != null && DeviceDownloads.instance.exists(path) ? path : null;
  }

  bool _covering = false;

  // Fetches the covers missing beside the files, also of songs downloaded
  // before covers were kept. What fails is tried at the next copy or start.
  Future<void> _keepCovers() async {
    if (_covering) return;
    _covering = true;
    final profile = _profile;
    final failed = <String>{};
    try {
      for (final e in _entries.values.toList()) {
        if (profile != _profile) return;
        final path = _coverPath(e.track);
        if (path == null ||
            failed.contains(path) ||
            DeviceDownloads.instance.exists(path)) {
          continue;
        }
        try {
          await deleteLocalFile('$path.part');
          await fetchToFile(
              url: posterSrc(e.track.cover, 720, proxy: true),
              partPath: '$path.part',
              finalPath: path,
              expectedBytes: 0,
              onProgress: (_) {},
              cancelled: () => false);
        } catch (why) {
          failed.add(path);
          perf('audio: cover of ${e.track.id} not kept: $why');
        }
      }
    } finally {
      _covering = false;
    }
  }

  AudioDownloadState stateOf(AudioTrack t) {
    _load();
    final k = _k(t.pluginId, t.id);
    if (_files.containsKey(k)) return AudioDownloadState.ready;
    final e = _entries[k];
    return e == null
        ? AudioDownloadState.none
        : e.failed
            ? AudioDownloadState.failed
            : AudioDownloadState.waiting;
  }

  /// Why [t] failed; '' when it didn't, or nobody said.
  String errorOf(AudioTrack t) {
    _load();
    return _entries[_k(t.pluginId, t.id)]?.error ?? '';
  }

  /// Goes on with what an earlier run of the app left halfway: called once a
  /// profile is in, without waiting for a screen that lists the downloads.
  Future<void> resumePending() async {
    if (DeviceDownloads.instance.supported) _load();
  }

  /// This device's copy of [t]; null: only on the server.
  String? fileFor(AudioTrack t) {
    _load();
    final path = _files[_k(t.pluginId, t.id)];
    if (path == null || DeviceDownloads.instance.exists(path)) return path;
    // Gone from the disk behind the app's back.
    _onCopies();
    return null;
  }

  /// Everything asked for from [pluginId]: the last request first, an album
  /// in its own order.
  List<AudioTrack> tracksOf(String pluginId) {
    _load();
    final byBatch = <int, List<AudioTrack>>{};
    for (final e in _entries.values) {
      if (e.track.pluginId == pluginId) (byBatch[e.batch] ??= []).add(e.track);
    }
    return [
      for (final n in byBatch.keys.toList()..sort((a, b) => b.compareTo(a)))
        ...byBatch[n]!
    ];
  }

  /// How many of [tracks] were actually asked for now.
  int request(List<AudioTrack> tracks) {
    _load();
    if (_profile!.isEmpty) return 0;
    var n = 0;
    final batch =
        _entries.values.fold(0, (m, e) => e.batch > m ? e.batch : m) + 1;
    final plugins = <String>{};
    for (final t in tracks) {
      final s = stateOf(t);
      if (s == AudioDownloadState.ready || s == AudioDownloadState.waiting) {
        continue;
      }
      _entries[_k(t.pluginId, t.id)] = _Entry(t, batch: batch);
      plugins.add(t.pluginId);
      n++;
    }
    if (n == 0) return 0;
    plugins.forEach(_save);
    notifyListeners();
    _go();
    return n;
  }

  /// Off this device, and off the server, which had it only for this.
  Future<void> remove(AudioTrack t) async {
    _load();
    final cover = _coverPath(t);
    final e = _entries.remove(_k(t.pluginId, t.id));
    _save(t.pluginId);
    notifyListeners();
    var id = e?.downloadId ?? '';
    if (id.isEmpty) {
      id = DeviceDownloads.instance
              .localCopies()
              .where((r) => r.pluginId == t.pluginId && r.mediaId == t.id)
              .firstOrNull
              ?.downloadId ??
          '';
    }
    if (id.isEmpty) return;
    await DeviceDownloads.instance.removeLocal(id);
    // The rest of the album may still use it.
    if (cover != null &&
        !_entries.values.any((e) => _coverPath(e.track) == cover)) {
      await deleteLocalFile(cover);
    }
    await getIt<MediaRepository>().deleteDownload(id);
  }

  /// [downloadId] was taken away from the downloads page: the song isn't
  /// waited for any more, nor listed. One still on this device stays (only
  /// the server's copy went).
  void forget(String downloadId) {
    if (downloadId.isEmpty || !DeviceDownloads.instance.supported) return;
    _load();
    final gone = [
      for (final MapEntry(:key, :value) in _entries.entries)
        if (value.downloadId == downloadId && !_files.containsKey(key)) key
    ];
    if (gone.isEmpty) return;
    final plugins = {for (final k in gone) _entries.remove(k)!.track.pluginId};
    plugins.forEach(_save);
    notifyListeners();
  }

  Iterable<_Entry> get _waiting => _entries.entries
      .where((e) => !e.value.failed && !_files.containsKey(e.key))
      .map((e) => e.value);

  void _go() {
    if (_waiting.isEmpty) return;
    _timer ??= Timer.periodic(pollEvery, (_) => _poll());
    unawaited(_send());
  }

  void _fail(_Entry e, Object why) {
    perf('audio: download of ${e.track.id} failed: $why');
    e.failed = true;
    e.error = '$why';
    _save(e.track.pluginId);
    notifyListeners();
  }

  /// The server can't be asked now, as opposed to its saying no.
  static bool _unreachable(Object e) =>
      e is TimeoutException ||
      e is GrpcError &&
          (e.code == StatusCode.unavailable ||
              e.code == StatusCode.deadlineExceeded ||
              e.code == StatusCode.cancelled ||
              e.code == StatusCode.unauthenticated);

  // An answer that is an error: a few more goes, then it is given up on, or
  // one song would hold back all those after it.
  static const _maxRefusals = 3;
  void _refused(_Entry e, Object why) {
    if (++e.refusals >= _maxRefusals) _fail(e, grpcMessage(why));
  }

  // Asks the server for what it wasn't asked yet, a few at a time.
  Future<void> _send() async {
    if (_sending) return;
    _sending = true;
    final profile = _profile;
    final repo = getIt<MediaRepository>();
    // Refused in this round: the next poll tries them again.
    final later = <_Entry>{};
    bool toAsk(_Entry e) => e.downloadId.isEmpty && !later.contains(e);
    try {
      while (profile == _profile) {
        final first = _waiting.where(toAsk).firstOrNull;
        if (first == null) return;
        final plugin = first.track.pluginId;
        final group = _waiting
            .where((e) => toAsk(e) && e.track.pluginId == plugin)
            .take(_batch)
            .toList();
        final items = <CreateDownloadItem>[];
        for (final e in group) {
          final t = e.track;
          final StreamsResponse streams;
          try {
            streams = await repo.getStreams(plugin, t.id);
          } catch (why) {
            if (_unreachable(why)) rethrow;
            later.add(e);
            _refused(e, why);
            continue;
          }
          final id = choosePlaySource(streams.sources, pluginId: plugin)?.id;
          if (id == null) {
            _fail(e, 'Nessuna sorgente disponibile');
            continue;
          }
          items.add(CreateDownloadItem(
              streamId: id,
              mediaId: t.id,
              // The downloads page puts an album or a show together.
              parentId: t.isPodcast ? t.showId : t.albumId,
              seriesTitle: t.isPodcast ? t.subtitle : t.album,
              title: t.title,
              poster: t.cover));
        }
        if (profile != _profile) return;
        if (items.isEmpty) continue;
        final CreateDownloadsResponse r;
        try {
          r = await repo.createDownloads(
              CreateDownloadsRequest(pluginId: plugin, items: items));
        } catch (why) {
          if (_unreachable(why)) rethrow;
          for (final e in group) {
            if (e.failed || !later.add(e)) continue;
            _refused(e, why);
          }
          continue;
        }
        if (profile != _profile) return;
        final ids = {for (final d in r.downloads) d.mediaId: d.downloadId};
        for (final e in group) {
          if (e.failed || later.contains(e)) continue;
          e.downloadId = ids[e.track.id] ?? '';
          if (e.downloadId.isEmpty) _fail(e, 'Il server non lo ha accettato');
          // Taken away while the server was being asked.
          if (!_entries.containsValue(e) && e.downloadId.isNotEmpty) {
            unawaited(repo.deleteDownload(e.downloadId));
          }
        }
        _save(plugin);
      }
    } catch (e) {
      // No server now: a later poll tries again.
      _offline();
      perf('audio: download request failed: $e');
    } finally {
      _sending = false;
    }
  }

  Future<void> _poll() async {
    if (_waiting.isEmpty) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_polling || _skip-- > 0) return;
    _skip = 0;
    _polling = true;
    final profile = _profile;
    try {
      if (_waiting.any((e) => e.downloadId.isEmpty)) unawaited(_send());
      if (!_waiting.any((e) => e.downloadId.isNotEmpty)) return;
      final list = await getIt<MediaRepository>().listDownloads();
      if (profile != _profile) return;
      _errors = 0;
      final byId = {for (final d in list.downloads) d.downloadId: d};
      final device = DeviceDownloads.instance;
      for (final e in _waiting.toList()) {
        if (e.downloadId.isEmpty) continue;
        final d = byId[e.downloadId];
        if (d == null) {
          _fail(e, 'Il download non c\'è più sul server');
        } else if (d.status == 'failed' || d.status == 'canceled') {
          _fail(e, d.error);
        } else if (d.status == 'completed') {
          final t = device.transferFor(d.downloadId);
          if (t != null && t.error.isEmpty) continue; // on its way
          // Picks up from where it stopped; not for ever. Counted with no
          // record either: start() leaves one only when there is a file.
          if (++e.tries > 20) {
            _fail(e, t?.error ?? 'File non disponibile sul server');
          } else {
            device.start(d);
          }
        }
      }
    } catch (_) {
      _offline();
    } finally {
      _polling = false;
    }
  }

  void _offline() => _skip = 1 << (++_errors).clamp(0, 5);

  @visibleForTesting
  void resetForTest() {
    _skip = _errors = 0;
    _timer?.cancel();
    _timer = null;
    _profile = null;
    _entries.clear();
    _files = const {};
    _sending = _polling = _covering = false;
  }
}
