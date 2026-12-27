import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/auth_interceptor.dart';
import '../../core/grpc/clients/media_client.dart'
    show CreateDownloadRequest, DownloadInfo;
import '../../core/grpc/episode_numbering.dart' show EpisodeNumberings;
import '../../core/grpc/grpc_errors.dart' show grpcMessage;
import '../../core/perf_profile.dart' show tvUi;
import '../../core/utils/media_type.dart' show MediaKind;
import '../downloads/data/downloaded_index.dart';
import '../downloads/data/downloads_local_index.dart'
    show DownloadsLocalIndex, LocalDownloadRecord;
import '../downloads/device/device_downloads.dart';
import '../downloads/device/device_files.dart' show localFileExists;
import '../media/data/media_repository.dart';
import '../media/plugin_kinds.dart';
import '../player/source_preference.dart' show choosePlaySource;
import 'audio_track.dart';

/// Where one track stands: not on this device, being fetched (from the
/// server or copied onto the disk), playable here, or the last try failed.
enum AudioDownloadPhase { absent, onServer, copying, downloaded, failed }

@immutable
class AudioDownloadState {
  final AudioDownloadPhase phase;

  /// 0..1 while [AudioDownloadPhase.onServer] (server prep) or
  /// [AudioDownloadPhase.copying] (bytes onto the disk).
  final double progress;

  /// Why it failed — the server's own reason when it said "not
  /// downloadable", the copy error otherwise.
  final String error;

  const AudioDownloadState(this.phase, {this.progress = 0, this.error = ''});

  static const absent = AudioDownloadState(AudioDownloadPhase.absent);
  static const downloaded =
      AudioDownloadState(AudioDownloadPhase.downloaded, progress: 1);

  bool get isDownloaded => phase == AudioDownloadPhase.downloaded;
  bool get isInProgress =>
      phase == AudioDownloadPhase.onServer ||
      phase == AudioDownloadPhase.copying;
}

/// The reason a download could not be started (server said no, or the call
/// failed). Carries the server's own [reason] so the UI can show it.
class AudioDownloadException implements Exception {
  final String reason;
  const AudioDownloadException(this.reason);

  @override
  String toString() => reason;
}

/// Offline songs and podcast episodes: ask the server to prepare the track
/// and then copy it onto this device with [DeviceDownloads] (the very same
/// machinery movies use), so [AudioController] can play the file with no
/// network at all.
///
/// The server download is per account, the copy per profile and per device:
/// a track started by "anna" is filed under her profile and is invisible to
/// another one ([localPath] only ever looks at the active profile).
///
/// Nothing here talks to the disk or to dart:io directly: every file detail
/// goes through `device_files.dart`, which is a no-op stub in a web build
/// (and then [supported] is false and every method here does nothing).
class AudioDownloads extends ChangeNotifier {
  AudioDownloads._();
  static final AudioDownloads instance = AudioDownloads._();

  /// How often the server side of the downloads in progress is checked.
  @visibleForTesting
  Duration pollInterval = const Duration(seconds: 3);

  /// Poll rounds that may fail in a row before the track is given up on.
  @visibleForTesting
  int maxPollFailures = 4;

  final Map<String, _Pending> _pending = {};

  // Asked for, the server hasn't answered yet: a second tap joins the first.
  final Map<String, Future<void>> _starting = {};

  // Failures stay visible until the track is tried again or removed.
  final Map<String, AudioDownloadState> _failed = {};

  Timer? _timer;
  bool _polling = false;
  int _pollFailures = 0;

  /// This device can keep files for later (false in a web build).
  bool get supported => DeviceDownloads.instance.supported;

  /// Whether the "Scarica" entries are offered at all: the device can keep
  /// files, and the screens that offer it are the phone's — the TV and
  /// desktop audio UIs have none, so there the entries don't show up.
  bool get offersDownload => supported && !tvUi;

  /// True while a poll timer is running — no timer at all when nothing is
  /// in progress.
  @visibleForTesting
  bool get watching => _timer != null;

  /// For tests only: drops what is in memory, the way a new run of the app
  /// does. The device's files and the saved list are left alone, so
  /// [resumePending] has something to pick up.
  @visibleForTesting
  void resetForTest() {
    _timer?.cancel();
    _timer = null;
    _pending.clear();
    _starting.clear();
    _failed.clear();
    _polling = false;
    _pollFailures = 0;
    notifyListeners();
  }

  static String _key(AudioTrack t) => '${t.pluginId}\u0000${t.id}';

  static String? get _pid {
    try {
      return getIt<AuthInterceptor>().profileId;
    } catch (_) {
      return null;
    }
  }

  /// The playable copy on this device for the active profile, or null (no
  /// copy, another profile's copy, or the file went missing).
  String? localPath(AudioTrack t) {
    if (!supported || t.id.isEmpty) return null;
    final pid = _pid;
    if (pid == null || pid.isEmpty) return null;
    try {
      final records = DownloadsLocalIndex(getIt<SharedPreferences>()).copiesOf(
        pid,
        t.pluginId,
        t.id,
      );
      for (final r in records) {
        if (r.localPath.isNotEmpty && localFileExists(r.localPath)) {
          return r.localPath;
        }
      }
    } catch (_) {
      // No prefs/index yet: the network path is the safe one.
    }
    return null;
  }

  AudioDownloadState state(AudioTrack t) {
    final k = _key(t);
    if (_pending.containsKey(k)) return _pending[k]!.state;
    if (localPath(t) != null) return AudioDownloadState.downloaded;
    return _failed[k] ?? AudioDownloadState.absent;
  }

  /// The songs and episodes copied onto this device for the active profile
  /// (only [pluginId]'s when one is given), newest first the way the local
  /// index lists them. What is here plays with no network at all.
  List<AudioTrack> onDevice({String pluginId = ''}) {
    if (!supported) return const [];
    try {
      return [
        for (final r in DeviceDownloads.instance.localCopies())
          if (PluginKinds.isAudio(r.pluginId) &&
              (pluginId.isEmpty || r.pluginId == pluginId))
            audioTrackOf(r)
      ];
    } catch (_) {
      // No prefs/index yet: nothing is on the device as far as we know.
      return const [];
    }
  }

  /// Queues this track on the server and, when it is ready, copies it onto
  /// this device; completes when the file is here, throws when any step
  /// fails. Already on the device (or already in flight): returns at once.
  Future<void> download(AudioTrack t) {
    final k = _key(t);
    return _starting[k] ??= _download(t).whenComplete(() {
      _starting.remove(k);
    });
  }

  /// [knownId] skips the server round trip: it is a track a previous run of
  /// the app had already asked for, so the download is polled as it is
  /// instead of being asked for again ([resumePending]).
  Future<void> _download(AudioTrack t, {String? knownId}) async {
    if (!supported) return;
    final k = _key(t);
    final running = _pending[k];
    if (running != null) return running.done.future;
    if (localPath(t) != null) return;
    _failed.remove(k);

    try {
      final p = _Pending(
        knownId ?? (await _request(t)).downloadId,
        track: t,
        profileId: _pid ?? '',
        state: const AudioDownloadState(AudioDownloadPhase.onServer),
      );
      _pending[k] = p;
      if (knownId == null) _remember(t, p.downloadId);
      DownloadedIndex.instance.markRequested(t.pluginId, [t.id]);
      _watch();
      notifyListeners();
      await p.done.future;
    } on _Removed {
      // Taken away by the user: not a failure to show.
    } catch (e) {
      // Whatever went wrong — the server's "not downloadable", a refused
      // CreateDownload, a copy that broke — stays visible on the track.
      _failed[k] = AudioDownloadState(
        AudioDownloadPhase.failed,
        error: e is AudioDownloadException ? e.reason : grpcMessage(e),
      );
      _settle();
      notifyListeners();
      rethrow;
    }
  }

  /// One at a time, so a whole album is not N server jobs at once. A track
  /// that fails (or is not downloadable) does not stop the rest.
  Future<void> downloadAll(List<AudioTrack> tracks) async {
    if (!supported) return;
    for (final t in tracks) {
      if (localPath(t) != null) continue;
      try {
        await download(t);
      } catch (_) {
        // Kept in [state] for the UI; the next one still goes.
      }
    }
  }

  /// Picks up by itself what an earlier run of the app had asked for and had
  /// not copied yet — the app was closed while the server was still
  /// preparing it. The list is that profile's only, and with nothing on it
  /// no timer is started at all.
  Future<void> resumePending() async {
    if (!supported) return;
    final pid = _pid;
    if (pid == null || pid.isEmpty) return;
    final rows = _readPending(pid);
    if (rows.isEmpty) return;
    // One at a time, like [downloadAll], and a track that fails leaves its
    // reason in [state] for whoever looks at it.
    for (final r in rows) {
      final k = _key(r.track);
      if (localPath(r.track) != null) {
        _forget(k); // it is here already: nothing to pick up
        continue;
      }
      if (_pending.containsKey(k)) continue;
      try {
        await _download(r.track, knownId: r.downloadId);
      } catch (_) {
        // Nothing is waiting on this future: the sheet shows the reason.
      }
    }
  }

  /// Drops this device's copy of the track (and stops a copy in progress)
  /// and gives up on a server download that is still going. The server's
  /// copy of a completed download is left alone, like
  /// [DeviceDownloads.removeLocal] does.
  Future<void> remove(AudioTrack t) async {
    if (!supported) return;
    final k = _key(t);
    final pid = _pid ?? '';
    final p = _pending.remove(k);
    _failed.remove(k);
    final ids = {
      if (p != null) p.downloadId,
      for (final r in DownloadsLocalIndex(getIt<SharedPreferences>())
          .copiesOf(pid, t.pluginId, t.id))
        r.downloadId,
    };
    for (final id in ids) {
      await DeviceDownloads.instance.removeLocal(id);
      if (p != null && id == p.downloadId) {
        unawaited(getIt<MediaRepository>().cancelDownload(id));
        if (!p.done.isCompleted) {
          p.done.completeError(const _Removed());
        }
      }
    }
    _forget(k);
    _settle();
    unawaited(DownloadedIndex.instance.refresh(force: true));
    notifyListeners();
  }

  Future<DownloadInfo> _request(AudioTrack t) async {
    final repo = getIt<MediaRepository>();
    final streams = await repo.getStreams(t.pluginId, t.id);
    final source = choosePlaySource(streams.sources, pluginId: t.pluginId);
    if (source == null) {
      throw const AudioDownloadException('Nessuna sorgente disponibile');
    }
    final options = await repo.getDownloadOptions(t.pluginId, source.id);
    if (!options.available || options.variants.isEmpty) {
      throw AudioDownloadException(options.unavailableReason.isNotEmpty
          ? options.unavailableReason
          : 'Non scaricabile');
    }
    // The first variant: audio has no picture to choose, the server lists
    // them best-first.
    final parentId = t.isPodcast ? t.showId : t.albumId;
    try {
      return await repo.createDownload(CreateDownloadRequest(
        pluginId: t.pluginId,
        streamId: source.id,
        variantId: options.variants.first.id,
        mediaId: t.id,
        parentId: parentId,
        title: t.title,
        seriesTitle: t.isPodcast ? t.subtitle : t.album,
        poster: t.cover,
        episodeNumbering: EpisodeNumberings.of(t.pluginId, parentId),
      ));
    } catch (e) {
      throw AudioDownloadException(grpcMessage(e));
    }
  }

  /// What one profile asked for and does not have yet, so the copy resumes
  /// at the next start: the server's download id (polled as it is, instead of
  /// asked for again) and the track, to list, play and remove it.
  static String _pendingKey(String profileId) =>
      'audio.downloads.pending:$profileId';

  static SharedPreferences get _prefs => getIt<SharedPreferences>();

  List<_ResumeRow> _readPending(String profileId) {
    try {
      final list = jsonDecode(_prefs.getString(_pendingKey(profileId)) ?? '');
      if (list is! List) return const [];
      final rows = <_ResumeRow>[];
      for (final e in list) {
        if (e is! Map || e['download'] is! String) continue;
        final t = AudioTrack.fromJson(e['plugin'] as String? ?? '', e['track']);
        if (t != null && t.id.isNotEmpty) {
          rows.add(_ResumeRow(e['download'] as String, t));
        }
      }
      return rows;
    } catch (_) {
      // Unreadable: nothing to resume, and no reason to fail the start-up.
      return const [];
    }
  }

  void _remember(AudioTrack t, String downloadId) {
    final pid = _pid;
    if (pid == null || pid.isEmpty) return;
    final k = _key(t);
    _writePending(pid, [
      for (final r in _readPending(pid))
        if (_key(r.track) != k) r,
      _ResumeRow(downloadId, t),
    ]);
  }

  void _forget(String k, [String? profileId]) {
    final pid = profileId ?? _pid;
    if (pid == null || pid.isEmpty) return;
    final rows = _readPending(pid);
    final kept = rows.where((r) => _key(r.track) != k).toList();
    if (kept.length == rows.length) return;
    _writePending(pid, kept);
  }

  void _writePending(String profileId, List<_ResumeRow> rows) {
    final key = _pendingKey(profileId);
    try {
      if (rows.isEmpty) {
        unawaited(_prefs.remove(key));
        return;
      }
      unawaited(_prefs.setString(
        key,
        jsonEncode([
          for (final r in rows)
            {
              'download': r.downloadId,
              'plugin': r.track.pluginId,
              'track': r.track.toJson(),
            }
        ]),
      ));
    } catch (_) {
      // No prefs to write to: only the resume is lost, not the download.
    }
  }

  void _watch() {
    _timer ??= Timer.periodic(pollInterval, (_) => unawaited(_tick()));
  }

  void _settle() {
    if (_pending.isNotEmpty) return;
    _timer?.cancel();
    _timer = null;
    _pollFailures = 0;
  }

  Future<void> _tick() async {
    if (_pending.isEmpty) {
      _settle();
      return;
    }
    if (_polling) return;
    _polling = true;
    try {
      final listed = await getIt<MediaRepository>().listDownloads();
      _pollFailures = 0;
      final byId = {for (final d in listed.downloads) d.downloadId: d};
      for (final e in _pending.entries.toList()) {
        await _advance(e.key, e.value, byId[e.value.downloadId]);
      }
    } catch (e) {
      if (++_pollFailures >= maxPollFailures) {
        final why = AudioDownloadException(grpcMessage(e));
        for (final e in _pending.entries.toList()) {
          _fail(e.key, e.value, why);
        }
      }
    } finally {
      _polling = false;
      _settle();
      notifyListeners();
    }
  }

  Future<void> _advance(String k, _Pending p, DownloadInfo? info) async {
    final device = DeviceDownloads.instance;
    if (info == null) {
      // Gone from the server: nothing to pick up again at the next start.
      _forget(k, p.profileId);
      _fail(k, p, const AudioDownloadException('Il download non c\'è più'));
      return;
    }
    switch (info.status) {
      case 'completed':
        // The server is done: hand the file to the same copier movies use.
        // Not for a profile that came after the one that asked: the copy is
        // filed under whoever is active right now (device_downloads.dart), so
        // starting it here would hand it to the wrong profile. It waits for
        // the one that asked to come back.
        if ((_pid ?? '') != p.profileId) return;
        if (device.localPathFor(info.downloadId) == null &&
            p.state.phase != AudioDownloadPhase.copying) {
          _set(p, const AudioDownloadState(AudioDownloadPhase.copying));
          device.start(info);
        }
        final path = device.localPathFor(info.downloadId);
        if (path != null) {
          p.state = AudioDownloadState.downloaded;
          _pending.remove(k);
          _forget(k, p.profileId);
          // Stop the polling before waking whoever is waiting, so a caller
          // that returns here never sees a timer still running.
          _settle();
          if (!p.done.isCompleted) p.done.complete();
          return;
        }
        final transfer = device.transferFor(info.downloadId);
        if (transfer == null) return;
        if (transfer.error.isNotEmpty) {
          _fail(k, p, AudioDownloadException(transfer.error));
          return;
        }
        _set(
            p,
            AudioDownloadState(
              AudioDownloadPhase.copying,
              progress: transfer.fraction,
            ));
      case 'failed':
      case 'canceled':
        // Final on the server: asking again is up to the user.
        _forget(k, p.profileId);
        _fail(
          k,
          p,
          AudioDownloadException(
              info.error.isNotEmpty ? info.error : 'Download non riuscito'),
        );
      default:
        _set(
            p,
            AudioDownloadState(
              AudioDownloadPhase.onServer,
              progress: info.progress.clamp(0.0, 1.0).toDouble(),
            ));
    }
  }

  void _set(_Pending p, AudioDownloadState s) {
    if (p.state.phase == s.phase && p.state.progress == s.progress) return;
    p.state = s;
  }

  void _fail(String k, _Pending p, AudioDownloadException e) {
    if (_pending[k] == p) _pending.remove(k);
    _settle();
    unawaited(DeviceDownloads.instance.cancel(p.downloadId));
    if (!p.done.isCompleted) p.done.completeError(e);
  }
}

class _Removed implements Exception {
  const _Removed();
}

/// A track a previous run asked for and this one has not copied yet.
class _ResumeRow {
  final String downloadId;
  final AudioTrack track;

  const _ResumeRow(this.downloadId, this.track);
}

class _Pending {
  final String downloadId;
  final AudioTrack track;

  /// The profile that asked for it: only that profile's device gets the copy.
  final String profileId;
  final Completer<void> done = Completer<void>();
  AudioDownloadState state;

  _Pending(this.downloadId,
      {required this.track, required this.profileId, required this.state});
}

/// The track a copy on the device stands for. The record carries no media
/// type, so a podcast plugin's episodes are told apart by the plugin's kind.
AudioTrack audioTrackOf(LocalDownloadRecord r) => AudioTrack(
      pluginId: r.pluginId,
      id: r.mediaId,
      title: r.title,
      subtitle: r.seriesTitle,
      cover: r.poster,
      mediaType: PluginKinds.ofId(r.pluginId) == MediaKind.podcast
          ? 'podcast'
          : 'music',
      duration: Duration(seconds: r.durationSec.round()),
      showId: r.parentId,
      albumId: r.parentId,
      album: r.seriesTitle,
    );
