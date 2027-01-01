// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/grpc/grpc_errors.dart';
import '../../../core/utils/media_type.dart';
import '../../media/data/media_repository.dart';
import '../../media/plugin_kinds.dart';
import '../audio_controller.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
import 'audio_widgets.dart';
import 'episode.dart';
import 'now_playing_screen.dart';

/// The film pages' routes, for something to listen to: whatever sent it to
/// `/player`, `/details` or `/browse` (a "continue" row, a hero, a link) gets
/// the audio page. null: not audio, the usual screen.
class AudioRoutes {
  AudioRoutes._();

  static Widget? player(
      String pluginId, String mediaId, Map<String, dynamic>? x) {
    final asked = launch(pluginId, mediaId, x);
    return asked == null ? null : _AudioLaunch(asked.$1, from: asked.$2);
  }

  /// What a `/player` link asks to hear, and from where. null: not audio.
  static (AudioTrack, Duration?)? launch(
      String pluginId, String mediaId, Map<String, dynamic>? x) {
    String s(String k) => x?[k] is String ? x![k] as String : '';
    var type = s('mediaType');
    if (!PluginKinds.isAudio(pluginId, type)) return null;
    if (type.isEmpty) type = _typeOf(pluginId);
    final podcast = type == 'podcast';
    final from = x?['seekTo'];
    return (
      AudioTrack(
        pluginId: pluginId,
        id: mediaId,
        title: s('title'),
        subtitle: podcast ? s('showTitle') : s('artist'),
        cover: s('poster'),
        mediaType: type,
        showId: podcast ? s('parentId') : '',
      ),
      from is num && from > 0 ? Duration(seconds: from.toInt()) : null,
    );
  }

  static Widget? details(
      String pluginId, String mediaId, CatalogItem? preview) {
    final type = preview?.mediaType ?? '';
    if (!PluginKinds.isAudio(pluginId, type)) return null;
    if (preview != null && preview.isDir) return audioPageOf(pluginId, preview);
    return _AudioDetails(pluginId, mediaId);
  }

  static Widget? browse(String pluginId, String parentId, String title) =>
      PluginKinds.isAudio(pluginId)
          ? audioPageOf(
              pluginId,
              CatalogItem(
                  id: parentId,
                  title: title,
                  mediaType: _typeOf(pluginId),
                  isDir: true))
          : null;

  static String _typeOf(String pluginId) =>
      PluginKinds.ofId(pluginId) == MediaKind.podcast ? 'podcast' : 'music';
}

class _AudioLaunch extends StatefulWidget {
  final AudioTrack track;
  final Duration? from;
  const _AudioLaunch(this.track, {this.from});

  @override
  State<_AudioLaunch> createState() => _AudioLaunchState();
}

class _AudioLaunchState extends State<_AudioLaunch> {
  @override
  void initState() {
    super.initState();
    // After this frame: play() rebuilds whatever shows the player.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        AudioController.instance.play([widget.track], from: widget.from);
      }
    });
  }

  @override
  Widget build(BuildContext context) => const NowPlayingScreen();
}

/// Only an id is known: is it a show or an episode, an album or a song?
class _AudioDetails extends StatefulWidget {
  final String pluginId;
  final String mediaId;
  const _AudioDetails(this.pluginId, this.mediaId);

  @override
  State<_AudioDetails> createState() => _AudioDetailsState();
}

class _AudioDetailsState extends State<_AudioDetails> {
  CatalogItem? _item;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await getIt<MediaRepository>()
          .getDetails(widget.pluginId, widget.mediaId);
      if (mounted) setState(() => _item = d.item);
    } catch (e) {
      if (mounted) setState(() => _error = grpcMessage(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    if (item != null && item.isDir) return audioPageOf(widget.pluginId, item);
    final t = item == null ? null : AudioTrack.fromItem(widget.pluginId, item);
    if (t != null && t.isPodcast) return EpisodeScreen(t);
    return AudioPage(title: item?.title ?? '', slivers: [
      if (_error != null)
        SliverToBoxAdapter(
            child: AudioMessage(_error!, onRetry: () {
          setState(() => _error = null);
          _load();
        }))
      else if (t == null)
        const SliverToBoxAdapter(child: AudioLoading())
      else ...[
        TrackSliver(tracks: [t], onTap: (_, __) => playAudio(context, [t])),
        if (t.notes.isNotEmpty)
          SliverToBoxAdapter(child: AudioMessage(t.notes)),
      ],
    ]);
  }
}
