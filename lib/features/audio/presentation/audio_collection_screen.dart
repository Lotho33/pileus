// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;

import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/grpc/grpc_errors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/utils/tap_guard.dart';
import '../../media/data/media_repository.dart';
import '../../media/my_list.dart';
import '../audio_controller.dart';
import '../audio_downloads.dart';
import '../audio_history.dart';
import '../audio_playlists.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
import 'audio_widgets.dart';
import 'cover_art.dart';
import 'mini_player.dart';
import 'track_tile.dart';

/// An album, a playlist or a podcast: cover, what it is, and its list. Also
/// the liked songs, the user's own playlists, and a genre (which holds
/// playlists, not songs).
class AudioCollectionScreen extends StatefulWidget {
  final String pluginId;
  final CatalogItem? item;

  /// A playlist of the user's own.
  final String? playlistId;

  const AudioCollectionScreen(
      {super.key, required this.pluginId, required CatalogItem this.item})
      : playlistId = null;
  const AudioCollectionScreen.liked(this.pluginId, {super.key})
      : item = null,
        playlistId = null;
  const AudioCollectionScreen.own(this.pluginId, String this.playlistId,
      {super.key})
      : item = null;

  @override
  State<AudioCollectionScreen> createState() => _AudioCollectionScreenState();
}

class _AudioCollectionScreenState extends State<AudioCollectionScreen> {
  List<AudioTrack>? _tracks;
  List<CatalogItem> _dirs = const [];
  String? _error;
  // Podcast: what the show is about.
  String _about = '';
  String _author = '';
  String _title = '';
  String _cover = '';
  bool _aboutOpen = false;

  bool get _remote => widget.item != null;
  bool get _podcast => widget.item?.mediaType == 'podcast';

  @override
  void initState() {
    super.initState();
    if (widget.playlistId != null) _openOwn();
    if (!_remote) return;
    _load();
    if (_podcast) _loadAbout();
  }

  Future<void> _load() async {
    try {
      final r = await getIt<MediaRepository>()
          .browse(widget.pluginId, widget.item!.id, '', cache: true);
      if (!mounted) return;
      setState(() {
        _error = null;
        _tracks = tracksOf(widget.pluginId, r.items, show: widget.item);
        _dirs = [
          for (final i in r.items)
            if (i.isDir) i
        ];
      });
    } catch (e) {
      if (mounted) setState(() => _error = grpcMessage(e));
    }
  }

  Future<void> _openOwn() async {
    try {
      await AudioPlaylists.instance.open(widget.playlistId!);
    } catch (e) {
      final gone = e is GrpcError && e.code == StatusCode.notFound;
      // Deleted elsewhere: not offered again among the lists played last.
      if (gone) {
        AudioHistory.forgetList(
            widget.pluginId, '$kPlaylistPrefix${widget.playlistId}');
      }
      if (mounted) {
        setState(() =>
            _error = gone ? 'Questa playlist non c\'è più.' : grpcMessage(e));
      }
    }
  }

  Future<void> _loadAbout() async {
    try {
      final d = await getIt<MediaRepository>()
          .getDetails(widget.pluginId, widget.item!.id);
      if (!mounted) return;
      setState(() {
        _about = d.item.extra['plot'] ?? '';
        _author = d.hasPodcast() ? d.podcast.author : '';
        // Opened from an episode: only the show's id was known.
        _title = d.item.title;
        _cover = d.item.posterUrl;
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_remote) return _page(widget.item!, _tracks);
    return ListenableBuilder(
      listenable: Listenable.merge([MyList.instance, AudioPlaylists.instance]),
      builder: (context, _) {
        final id = widget.playlistId;
        if (id == null) {
          return _page(likedItem(), [
            for (final i in MyList.instance.forPlugin(widget.pluginId))
              if (i.mediaType == 'music')
                if (MyList.toCatalogItem(i) case final c when !c.isDir)
                  AudioTrack.fromItem(widget.pluginId, c)
          ]);
        }
        final own = AudioPlaylists.instance.find(id);
        if (own == null) {
          // Still loading, gone, or just deleted: the page is on its way out.
          return AudioPage(title: 'Playlist', slivers: [
            if (_error case final e?) SliverToBoxAdapter(child: AudioMessage(e))
          ]);
        }
        return _page(ownPlaylistItem(own), own.tracks, own: own);
      },
    );
  }

  Widget _page(CatalogItem item, List<AudioTrack>? tracks,
      {AudioPlaylist? own}) {
    final title = item.title.isNotEmpty ? item.title : _title;
    final cover = item.posterUrl.isNotEmpty
        ? item.posterUrl
        : _cover.isNotEmpty
            ? _cover
            : tracks?.firstOrNull?.cover ?? '';
    final shown = item.clone()
      ..title = title
      ..posterUrl = cover;
    if (tracks != null && tracks.isEmpty && _dirs.isNotEmpty) {
      return AudioPage(title: title, slivers: [
        AudioGrid(pluginId: widget.pluginId, items: _dirs),
      ]);
    }
    // What the tint never touches: built once and handed to CoverTint as its
    // `child`, which the fade passes through instead of rebuilding at each of
    // its steps. Only the app bar and the gradient above it depend on it.
    final below = <Widget>[
      ..._list(shown, tracks, own),
      const SliverToBoxAdapter(child: SizedBox(height: 24)),
    ];
    return WithMiniPlayer(
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        body: CoverTint(
          url: cover,
          builder: (context, tint, child) {
            final top = item.id == kLikedId ? const Color(0xFF46359E) : tint;
            return CustomScrollView(slivers: [
              SliverAppBar(
                pinned: true,
                backgroundColor: Color.lerp(top, AppTheme.bg, .25),
                surfaceTintColor: Colors.transparent,
                foregroundColor: AppTheme.textHigh,
                title: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700)),
                actions: [if (own != null) _ownMenu(own)],
              ),
              SliverToBoxAdapter(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color.lerp(top, AppTheme.bg, .25)!, AppTheme.bg],
                    ),
                  ),
                  child: child,
                ),
              ),
              ...below,
            ]);
          },
          child: _header(shown, tracks, own),
        ),
      ),
    );
  }

  Widget _header(
      CatalogItem item, List<AudioTrack>? tracks, AudioPlaylist? own) {
    final subtitle = _author.isNotEmpty ? _author : item.extra['plot'] ?? '';
    final total = (tracks ?? const <AudioTrack>[])
        .fold(Duration.zero, (sum, t) => sum + t.duration);
    final facts = tracks == null || tracks.isEmpty
        ? ''
        : _podcast
            ? '${tracks.length} episodi'
            : [countSongs(tracks.length), formatEpisodeLength(total)]
                .where((s) => s.isNotEmpty)
                .join(' · ');
    final list = tracks ?? const <AudioTrack>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: DecoratedBox(
              decoration: const BoxDecoration(boxShadow: [
                BoxShadow(
                    color: Colors.black38,
                    blurRadius: 28,
                    offset: Offset(0, 10))
              ]),
              child: item.id == kLikedId
                  ? ListCover(item, size: 200)
                  : FullCover(item.posterUrl, size: 220, podcast: _podcast),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text(item.title,
            style: const TextStyle(
                color: AppTheme.textHigh,
                fontSize: 25,
                height: 1.15,
                fontWeight: FontWeight.w800)),
        if (subtitle.isNotEmpty && own == null) ...[
          const SizedBox(height: 6),
          Text(subtitle,
              style: const TextStyle(
                  color: AppTheme.textHigh,
                  fontSize: 14,
                  fontWeight: FontWeight.w600)),
        ],
        if (facts.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(facts,
              style: const TextStyle(color: AppTheme.textMid, fontSize: 12.5)),
        ],
        const SizedBox(height: 6),
        if (_podcast)
          SaveButton(pluginId: widget.pluginId, item: item, follow: true)
        else
          Row(children: [
            if (_remote) SaveButton(pluginId: widget.pluginId, item: item),
            const Spacer(),
            // An album and a playlist can be taken whole; a podcast is taken
            // episode by episode, from its own rows.
            DownloadAllButton(tracks: list),
            const SizedBox(width: 6),
            ShuffleButton(tracks: list, source: item),
            const SizedBox(width: 6),
            BigPlayButton(tracks: list, source: item),
          ]),
        if (_about.isNotEmpty)
          InkWell(
            onTap: () => setState(() => _aboutOpen = !_aboutOpen),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(_about,
                  maxLines: _aboutOpen ? null : 3,
                  overflow: _aboutOpen ? null : TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: AppTheme.textMid, fontSize: 13, height: 1.4)),
            ),
          ),
      ]),
    );
  }

  List<Widget> _list(
      CatalogItem item, List<AudioTrack>? tracks, AudioPlaylist? own) {
    Widget box(Widget w) => SliverToBoxAdapter(child: w);
    if (_error != null) {
      return [
        box(AudioMessage(_error!, onRetry: () {
          setState(() => _error = null);
          own != null ? _openOwn() : _load();
        }))
      ];
    }
    if (tracks == null) return [box(const AudioLoading())];
    if (tracks.isEmpty) {
      return [
        box(AudioMessage(own != null
            ? 'Questa playlist è vuota. Tieni premuto un brano e scegli '
                '«Aggiungi a una playlist».'
            : _remote
                ? 'Nessun contenuto'
                : 'Tocca il cuore su un brano per trovarlo qui.'))
      ];
    }
    if (own != null) return [_ownList(item, own, tracks)];
    final album = audioKindOf(item) == 'album';
    Widget rows(Map<String, EpisodeProgress> done) => SliverList.builder(
          itemCount: tracks.length,
          itemBuilder: (_, i) => TrackTile(
            track: tracks[i],
            number: album ? i + 1 : null,
            // Every song of an album has the same one.
            showCover: !album,
            progress: done[tracks[i].id],
            onTap: () => _podcast
                ? playAudio(context, [tracks[i]])
                : playAudio(context, tracks, index: i, source: item),
            onMenu: () => showTrackSheet(context, tracks[i]),
          ),
        );
    // Only a podcast has a position to read back, and only its rows move with
    // playback: everywhere else each row is already marked by the listener it
    // has, so rebuilding the whole list on a pause or a buffering would read
    // the positions and throw the result away.
    if (!_podcast) return [rows(const <String, EpisodeProgress>{})];
    // Rebuilt on play/pause: the episode's progress moves with it.
    return [
      ListenableBuilder(
        listenable: AudioController.instance,
        builder: (context, _) => rows(AudioHistory.positions(widget.pluginId)),
      ),
    ];
  }

  // ── the user's own playlist ───────────────────────────────────────────────

  Widget _ownList(
          CatalogItem item, AudioPlaylist own, List<AudioTrack> tracks) =>
      SliverReorderableList(
        itemCount: tracks.length,
        onReorderItem: (from, to) {
          final next = List.of(tracks);
          next.insert(to, next.removeAt(from));
          _save(own, tracks: next);
        },
        itemBuilder: (context, i) {
          final t = tracks[i];
          return Material(
            key: ValueKey(t.id),
            color: AppTheme.bg,
            child: Row(children: [
              Expanded(
                child: TrackTile(
                  track: t,
                  onTap: () =>
                      playAudio(context, tracks, index: i, source: item),
                  onMenu: () => showTrackSheet(context, t,
                      remove: () => _save(own, tracks: [
                            for (final x in tracks)
                              if (x.id != t.id) x
                          ])),
                ),
              ),
              ReorderableDragStartListener(
                index: i,
                child: const Padding(
                  padding: EdgeInsets.fromLTRB(4, 12, 14, 12),
                  child:
                      Icon(Icons.drag_handle_rounded, color: AppTheme.textLow),
                ),
              ),
            ]),
          );
        },
      );

  Future<void> _save(AudioPlaylist p,
      {String? name, List<AudioTrack>? tracks}) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok =
        await AudioPlaylists.instance.change(p, name: name, tracks: tracks);
    if (!ok) {
      messenger.showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Non è stato possibile salvare la playlist')));
    }
  }

  Widget _ownMenu(AudioPlaylist own) => PopupMenuButton<String>(
        tooltip: 'Altro',
        color: AppTheme.surface2,
        onSelected: (v) async {
          if (v == 'rename') {
            final name = await askPlaylistName(context, now: own.name);
            if (name != null && mounted) await _save(own, name: name);
          } else {
            await _delete(own);
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'rename', child: Text('Rinomina')),
          PopupMenuItem(value: 'delete', child: Text('Elimina playlist')),
        ],
      );

  Future<void> _delete(AudioPlaylist own) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('Eliminare «${own.name}»?',
            style: const TextStyle(color: AppTheme.textHigh)),
        actions: [
          TextButton(
              onPressed: () => popIfCurrent(d, false),
              child: const Text('Annulla')),
          FilledButton(
              onPressed: () => popIfCurrent(d, true),
              child: const Text('Elimina')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    if (await AudioPlaylists.instance.delete(own)) {
      AudioHistory.forgetList(own.pluginId, '$kPlaylistPrefix${own.id}');
      nav.pop();
    } else {
      // Rifiutato dal server: la playlist è già al suo posto, e chi ha
      // confermato deve saperlo invece di riprovare da zero.
      messenger.showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Non è stato possibile eliminare la playlist')));
    }
  }
}

/// "Scarica tutto" for an album or a playlist: nothing at all where the
/// device cannot keep files or on the TV/desktop UIs, "Già scaricato" (and
/// not offered again) once every track is here, and the server's own reason
/// when it refuses.
class DownloadAllButton extends StatelessWidget {
  final List<AudioTrack> tracks;

  const DownloadAllButton({super.key, required this.tracks});

  @override
  Widget build(BuildContext context) {
    final d = AudioDownloads.instance;
    if (!d.offersDownload || tracks.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: d,
      builder: (context, _) {
        final states = [for (final t in tracks) d.state(t)];
        final done = states.every((s) => s.isDownloaded);
        final busy = states.any((s) => s.isInProgress);
        return IconButton(
          onPressed: done || busy ? null : () => _all(context, tracks),
          tooltip: done
              ? 'Già scaricato'
              : busy
                  ? 'Download in corso'
                  : 'Scarica tutto',
          iconSize: 28,
          color: done ? AppTheme.primary : AppTheme.textMid,
          disabledColor: AppTheme.textLow,
          icon:
              Icon(done ? Icons.download_done_rounded : Icons.download_rounded),
        );
      },
    );
  }

  Future<void> _all(BuildContext context, List<AudioTrack> tracks) async {
    final messenger = ScaffoldMessenger.of(context);
    final d = AudioDownloads.instance;
    await d.downloadAll(tracks);
    if (!context.mounted) return;
    final ok = tracks.where((t) => d.state(t).isDownloaded).length;
    final bad = tracks
        .map(d.state)
        .where((s) => s.phase == AudioDownloadPhase.failed)
        .toList();
    final text = bad.isEmpty
        ? (ok == 1 ? 'Un brano sul telefono' : '$ok brani sul telefono')
        : bad.first.error;
    messenger.showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(text.isEmpty ? 'Download non riuscito' : text)));
  }
}
