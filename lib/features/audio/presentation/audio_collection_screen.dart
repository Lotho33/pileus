// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;

import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/grpc/grpc_errors.dart';
import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/utils/tap_guard.dart';
import '../../media/data/media_repository.dart';
import '../../media/my_list.dart';
import '../audio_controller.dart';
import '../audio_history.dart';
import '../audio_downloads.dart';
import '../audio_playlists.dart';
import '../audio_track.dart';
import '../list_pages.dart';
import 'audio_actions.dart';
import 'audio_host.dart';
import 'audio_library.dart' show AudioChip;
import 'audio_widgets.dart';
import 'cover_art.dart';
import 'episode.dart';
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
  const AudioCollectionScreen.downloaded(this.pluginId, {super.key})
      : item = null,
        playlistId = kDownloadedId;
  const AudioCollectionScreen.own(this.pluginId, String this.playlistId,
      {super.key})
      : item = null;

  @override
  State<AudioCollectionScreen> createState() => _AudioCollectionScreenState();
}

class _AudioCollectionScreenState extends State<AudioCollectionScreen> {
  List<AudioTrack>? _tracks;
  late final ListPages _pages =
      ListPages(widget.pluginId, widget.item?.id ?? '')..addListener(_onPages);
  List<CatalogItem> _dirs = const [];
  String? _error;
  // Podcast: what the show is about.
  String _about = '';
  String _author = '';
  String _title = '';
  String _cover = '';
  bool _aboutOpen = false;
  // Podcast: which episodes, and from which end.
  bool _toHear = false;
  bool _oldest = false;
  // The title in the bar, once the large one has scrolled away.
  final _scrolled = ValueNotifier(false);

  bool get _remote => widget.item != null;
  bool get _downloaded => widget.playlistId == kDownloadedId;
  bool get _podcast => widget.item?.mediaType == 'podcast';
  bool get _goesOn => _remote && _pages.more;

  @override
  void initState() {
    super.initState();
    if (widget.playlistId != null && !_downloaded) _openOwn();
    if (!_remote) return;
    _load();
    if (_podcast) _loadAbout();
  }

  @override
  void dispose() {
    _scrolled.dispose();
    _pages.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
      _scrolled.value = n.metrics.pixels > 250;
    }
    return false;
  }

  Future<void> _load() async {
    try {
      await _pages.first();
    } catch (e) {
      if (mounted) setState(() => _error = grpcMessage(e));
    }
  }

  void _onPages() {
    if (!mounted) return;
    setState(() {
      _error = null;
      _tracks = tracksOf(widget.pluginId, _pages.items, show: widget.item);
      _dirs = [
        for (final i in _pages.items)
          if (i.isDir) i
      ];
    });
  }

  // Under a list that goes on: asks for the next page as it comes near. Not a
  // plain sliver, whose child is built however far below it is.
  Widget _more() => SliverLayoutBuilder(
        builder: (_, c) => SliverToBoxAdapter(
          child: _pages.failed
              ? AudioMessage('Non è stato possibile caricare il resto.',
                  onRetry: _pages.next)
              : c.remainingCacheExtent > 0
                  ? _NextPage(
                      key: ValueKey(_pages.items.length), ask: _pages.next)
                  : const SizedBox(height: 80),
        ),
      );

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
      listenable: Listenable.merge(
          [MyList.instance, AudioPlaylists.instance, AudioDownloads.instance]),
      builder: (context, _) {
        final id = widget.playlistId;
        if (id == null) {
          return _page(likedItem(), likedSongs(widget.pluginId));
        }
        if (_downloaded) {
          final tracks = AudioDownloads.instance.tracksOf(widget.pluginId);
          return _page(
              downloadedItem(tracks.firstOrNull?.isPodcast ?? false), tracks);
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
        if (_remote && _pages.more) _more(),
      ]);
    }
    // Made once, not at each step of the tint's fade.
    final header = RepaintBoundary(child: _header(shown, tracks, own));
    final list = _list(shown, tracks, own);
    return WithMiniPlayer(
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        body: CoverTint(
          url: cover,
          builder: (context, tint, _) {
            final top = switch (item.id) {
              kLikedId => const Color(0xFF46359E),
              kDownloadedId => const Color(0xFF1F6B57),
              _ => tint,
            };
            return NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: CustomScrollView(slivers: [
                  SliverAppBar(
                    pinned: true,
                    backgroundColor: Color.lerp(top, AppTheme.bg, .25),
                    surfaceTintColor: Colors.transparent,
                    foregroundColor: AppTheme.textHigh,
                    title: ValueListenableBuilder(
                      valueListenable: _scrolled,
                      builder: (_, on, child) => AnimatedOpacity(
                          opacity: on ? 1 : 0,
                          duration: AppScale.motion(
                              const Duration(milliseconds: 160)),
                          child: child),
                      child: Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                    actions: [if (own != null) _ownMenu(own)],
                  ),
                  SliverToBoxAdapter(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color.lerp(top, AppTheme.bg, .25)!,
                            AppTheme.bg
                          ],
                        ),
                      ),
                      child: header,
                    ),
                  ),
                  ...list,
                  const SliverToBoxAdapter(child: SizedBox(height: 24)),
                ]));
          },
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
            ? '${tracks.length}${_goesOn ? '+' : ''} episodi'
            : [
                _goesOn ? '${tracks.length}+ brani' : countSongs(tracks.length),
                if (!_goesOn) formatEpisodeLength(total)
              ].where((s) => s.isNotEmpty).join(' · ');
    final list = tracks ?? const <AudioTrack>[];
    // An album's artist is one tap away; a collection of several has none.
    final by = audioKindOf(item) == 'album'
        ? list
            .where((t) =>
                t.artistId.isNotEmpty &&
                (subtitle.contains(t.subtitle) ||
                    list.every((x) => x.artistId == t.artistId)))
            .firstOrNull
        : null;
    final cover = DecoratedBox(
      decoration: const BoxDecoration(boxShadow: [
        BoxShadow(color: Colors.black38, blurRadius: 28, offset: Offset(0, 10))
      ]),
      child: item.id == kLikedId || item.id == kDownloadedId
          ? ListCover(item, size: 200)
          : FullCover(item.posterUrl, size: 220, podcast: _podcast),
    );
    // On a computer the cover stands beside the words, not above them.
    final wide = AudioPageHost.of(context) != null;
    final words =
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (!wide) ...[
        Center(
          child:
              Padding(padding: const EdgeInsets.only(right: 8), child: cover),
        ),
        const SizedBox(height: 20),
      ],
      Text(item.title,
          style: TextStyle(
              color: AppTheme.textHigh,
              fontSize: wide ? 34 : 25,
              height: 1.15,
              fontWeight: FontWeight.w800)),
      if (by != null)
        InkWell(
          onTap: () => openAudioItem(context, widget.pluginId, artistItem(by)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(by.subtitle,
                style: const TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 15,
                    fontWeight: FontWeight.w700)),
          ),
        ),
      if (subtitle.isNotEmpty && own == null && subtitle != by?.subtitle) ...[
        SizedBox(height: by == null ? 6 : 0),
        Text(subtitle,
            style: TextStyle(
                color: by == null ? AppTheme.textHigh : AppTheme.textMid,
                fontSize: by == null ? 14 : 12.5,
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
          IconButton(
            onPressed: () => showListSheet(context, widget.pluginId, item),
            tooltip: 'Altro',
            icon: const Icon(Icons.more_vert_rounded, color: AppTheme.textMid),
          ),
          if (wide) const SizedBox(width: 12) else const Spacer(),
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
    ]);
    return Padding(
      padding: wide
          ? const EdgeInsets.fromLTRB(32, 12, 32, 18)
          : const EdgeInsets.fromLTRB(16, 8, 8, 10),
      child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              cover,
              const SizedBox(width: 28),
              Expanded(child: words),
            ])
          : words,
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
                : _downloaded
                    ? 'Qui trovi quello che scarichi su questo dispositivo.'
                    : 'Tocca il cuore su un brano per trovarlo qui.'))
      ];
    }
    if (own != null) return [_ownList(item, own, tracks)];
    if (_podcast) return _episodes(tracks);
    final album = audioKindOf(item) == 'album';
    return [
      SliverList.builder(
        itemCount: tracks.length,
        itemBuilder: (_, i) => TrackTile(
          track: tracks[i],
          number: album ? i + 1 : null,
          // Every song of an album has the same one.
          showCover: !album,
          swipe: true,
          onTap: () => playAudio(context, tracks, index: i, source: item),
          onMenu: () => showTrackSheet(context, tracks[i]),
        ),
      ),
      if (_goesOn) _more(),
    ];
  }

  List<Widget> _episodes(List<AudioTrack> tracks) => [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 8, 0),
            child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  AudioChip(
                      label: 'Da ascoltare',
                      on: _toHear,
                      onTap: () => setState(() => _toHear = !_toHear)),
                  TextButton.icon(
                    onPressed: () {
                      setState(() => _oldest = !_oldest);
                      // The first ones are on the last page.
                      if (_oldest) _pages.all();
                    },
                    style:
                        TextButton.styleFrom(foregroundColor: AppTheme.textMid),
                    icon: const Icon(Icons.swap_vert_rounded, size: 20),
                    label: Text(_oldest ? 'Meno recenti' : 'Più recenti'),
                  ),
                ]),
          ),
        ),
        if (_oldest && _goesOn)
          SliverToBoxAdapter(
              child: _pages.failed
                  ? AudioMessage('Non è stato possibile caricare il resto.',
                      onRetry: _pages.all)
                  : const AudioLoading())
        else ...[
          // Rebuilt on play/pause: the episode's progress moves with it.
          ListenableBuilder(
            listenable: Listenable.merge(
                [AudioController.instance, AudioHistory.changes]),
            builder: (context, _) {
              final heard = AudioHistory.positions(widget.pluginId);
              final shown = [
                for (final t in _oldest ? tracks.reversed : tracks)
                  if (!_toHear || !(heard[t.id]?.done ?? false)) t
              ];
              if (shown.isEmpty) {
                if (_goesOn) return const SliverToBoxAdapter();
                return const SliverToBoxAdapter(
                    child: AudioMessage('Li hai ascoltati tutti.'));
              }
              return SliverList.builder(
                itemCount: shown.length,
                itemBuilder: (_, i) => EpisodeTile(
                    key: ValueKey(shown[i].id),
                    track: shown[i],
                    progress: heard[shown[i].id]),
              );
            },
          ),
          if (_goesOn) _more(),
        ],
      ];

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
                  swipe: true,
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
      // Refused by the server: the playlist is back in its place already, and
      // whoever confirmed has to know instead of trying again from scratch.
      messenger.showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Non è stato possibile eliminare la playlist')));
    }
  }
}

/// Built when the end of the list comes near: that is when it asks.
class _NextPage extends StatefulWidget {
  final VoidCallback ask;
  const _NextPage({super.key, required this.ask});

  @override
  State<_NextPage> createState() => _NextPageState();
}

class _NextPageState extends State<_NextPage> {
  @override
  void initState() {
    super.initState();
    // After the frame: the answer may redraw the page being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.ask();
    });
  }

  @override
  Widget build(BuildContext context) => const AudioLoading();
}
