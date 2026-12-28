import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/utils/media_type.dart';
import 'new_episodes.dart';

/// What each plugin is for: music, podcasts, or the usual video home.
///
/// Told by the capability the plugin declares ("music", "podcast"), else by
/// its catalogs. The catalogs alone aren't enough: the server leaves out
/// those that came back empty, and a music plugin with none listed used to
/// get the film home, with its "Dettagli" page and the video player. So what
/// was learnt once is remembered.
class PluginKinds {
  PluginKinds._();

  static const _key = 'plugin_kinds';
  static Map<String, MediaKind>? _known;

  static SharedPreferences? get _prefs =>
      getIt.isRegistered<SharedPreferences>()
          ? getIt<SharedPreferences>()
          : null;

  static Map<String, MediaKind> _load() {
    final known = _known;
    if (known != null) return known;
    final out = <String, MediaKind>{};
    try {
      final raw = _prefs?.getString(_key);
      if (raw != null) {
        (jsonDecode(raw) as Map).forEach((id, kind) {
          final k = MediaKind.values.asNameMap()[kind];
          if (k != null) out['$id'] = k;
        });
      }
    } catch (_) {}
    return _known = out;
  }

  static void _remember(String id, MediaKind kind) {
    if (id.isEmpty) return;
    final known = _load();
    if (known[id] == kind) return;
    known[id] = kind;
    _prefs?.setString(
        _key, jsonEncode({for (final e in known.entries) e.key: e.value.name}));
  }

  static final _downloads = <String>{};

  /// Its songs and episodes can be kept on the device.
  static bool canDownload(String pluginId) => _downloads.contains(pluginId);

  static MediaKind of(PluginInfo p) {
    p.capabilities.contains('download')
        ? _downloads.add(p.pluginId)
        : _downloads.remove(p.pluginId);
    MediaKind? kind;
    if (p.capabilities.contains('music')) {
      kind = MediaKind.music;
    } else if (p.capabilities.contains('podcast')) {
      kind = MediaKind.podcast;
    } else if (p.catalogs.isNotEmpty) {
      final kinds = {
        for (final c in p.catalogs)
          // The app's own row of series says nothing about the plugin.
          if (!isNewEpisodesCatalog(c.id)) mediaKindOf(c.type)
      };
      final only = kinds.length == 1 ? kinds.first : MediaKind.standard;
      kind = only == MediaKind.music || only == MediaKind.podcast
          ? only
          : MediaKind.standard;
    }
    if (kind == null) return ofId(p.pluginId);
    _remember(p.pluginId, kind);
    return kind;
  }

  /// For whoever only has an id: a "continue watching" row, a route.
  static MediaKind ofId(String pluginId) =>
      _load()[pluginId] ?? MediaKind.standard;

  /// Something of [mediaType] was played or saved from [pluginId]: enough to
  /// tell an audio plugin that lists nothing yet.
  static void note(String pluginId, String mediaType) {
    if (isAudioMediaType(mediaType) && !_load().containsKey(pluginId)) {
      _remember(pluginId, mediaKindOf(mediaType));
    }
  }

  /// [mediaType] when the item says it, else what its plugin is for.
  static bool isAudio(String pluginId, [String mediaType = '']) =>
      mediaType.isNotEmpty
          ? isAudioMediaType(mediaType)
          : ofId(pluginId) == MediaKind.music ||
              ofId(pluginId) == MediaKind.podcast;

  static void resetForTest() {
    _known = null;
    _downloads.clear();
  }
}
