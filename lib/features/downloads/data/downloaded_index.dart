import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/di/injection.dart';
import '../../../core/grpc/auth_interceptor.dart';
import '../../../core/grpc/clients/media_client.dart' show DownloadInfo;
import '../../media/data/media_repository.dart';
import '../device/device_downloads.dart';

/// What the active profile already downloaded (or is downloading), by
/// plugin + media id — so a details screen shows "Scaricato" instead of
/// offering the same episode/movie again (the server would answer with the
/// download it already has anyway). One ListDownloads shared by every
/// button on screen, refreshed at most every [_ttl]; copies on this device
/// count too, so it also answers offline.
class DownloadedIndex extends ChangeNotifier {
  DownloadedIndex._() {
    // A copy taken off this device changes the answer as much as one gone
    // from the server.
    DeviceDownloads.instance.copies.addListener(notifyListeners);
  }
  static final DownloadedIndex instance = DownloadedIndex._();

  static const _ttl = Duration(seconds: 20);
  // Statuses that mean "you have it, or it is coming".
  static const _active = {
    'queued',
    'scheduled',
    'running',
    'paused',
    'completed',
  };

  Set<String> _server = {};
  String? _profile;
  DateTime? _at;
  Future<void>? _loading;

  // Lists are numbered when asked for: whoever reads one (this index, the
  // downloads page) hands it over, and one asked for before the last taken in
  // is late news — it would bring a deleted download back.
  int _asked = 0, _taken = 0;
  // Requested and not in a list asked for since.
  final _marked = <String, int>{};

  static String? get _pid => getIt.isRegistered<AuthInterceptor>()
      ? getIt<AuthInterceptor>().profileId
      : null;

  static String _key(String pluginId, String mediaId) =>
      '$pluginId\u0000$mediaId';

  bool has(String pluginId, String mediaId) {
    if (mediaId.isEmpty) return false;
    final k = _key(pluginId, mediaId);
    if (_profile == _pid && _server.contains(k)) {
      return true;
    }
    return DeviceDownloads.instance.hasLocalCopy(pluginId, mediaId);
  }

  /// Fetches the list unless a fresh one (same profile) is already here.
  Future<void> refresh({bool force = false}) {
    final pid = _pid;
    final fresh = _at != null &&
        _profile == pid &&
        DateTime.now().difference(_at!) < _ttl;
    if (fresh && !force) return Future.value();
    return _loading ??= _load(pid).whenComplete(() => _loading = null);
  }

  Future<void> _load(String? pid) async {
    final asked = ask();
    try {
      final resp = await getIt<MediaRepository>().listDownloads();
      take(resp.downloads, asked, pid);
    } catch (_) {
      // Offline or downloads off: local copies still answer has().
    }
  }

  /// To be called before asking the server for the list given to [take].
  int ask() => ++_asked;

  /// The profile whose downloads a list asked for now is about.
  String? get profile => _pid;

  /// Takes in a list just read. The details screens open under the downloads
  /// page follow at once, not at their next refresh.
  void take(Iterable<DownloadInfo> downloads, int asked, String? pid) {
    if (asked < _taken) return;
    _taken = asked;
    // What markRequested() added while this list was in flight has to
    // survive: the server computed its answer before the download was queued.
    if (pid != _profile) _marked.clear();
    _marked.removeWhere((_, at) => at < asked);
    _server = {
      for (final d in downloads)
        if (_active.contains(d.status)) _key(d.pluginId, d.mediaId),
      ..._marked.keys,
    };
    _profile = pid;
    _at = DateTime.now();
    notifyListeners();
  }

  /// A download was just requested: mark it at once, the next list confirms.
  void markRequested(String pluginId, Iterable<String> mediaIds) {
    if (_profile != _pid) {
      _server = {};
      _marked.clear();
    }
    final keys = [for (final m in mediaIds) _key(pluginId, m)];
    _server = {..._server, ...keys};
    for (final k in keys) {
      _marked[k] = _asked;
    }
    _profile = _pid;
    notifyListeners();
  }
}
