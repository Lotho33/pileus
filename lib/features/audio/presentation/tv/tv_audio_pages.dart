// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/di/injection.dart';
import '../../../../core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import '../../../../core/grpc/grpc_errors.dart';
import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/media_type.dart';
import '../../../../shared/utils/held_glide.dart';
import '../../../../shared/utils/tap_guard.dart';
import '../../../../shared/widgets/pileus_spinner.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import '../../../media/data/media_repository.dart';
import '../../../media/my_list.dart';
import '../../../media/plugin_kinds.dart';
import '../../audio_controller.dart';
import '../../audio_history.dart';
import '../../audio_playlists.dart';
import '../../audio_track.dart';
import '../../list_pages.dart';
import '../audio_actions.dart' show countSongs, kLikedId, playAudio;
import '../audio_motion.dart' show PlayingBars;
import '../audio_widgets.dart' show ListCover;
import '../cover_art.dart';
import '../track_tile.dart' show AudioCover;
import 'tv_now_playing.dart';
import 'tv_shelves.dart';
import 'tv_track_menu.dart';

/// OK on anything to listen to: a list opens its page, a song plays with the
/// ones around it after it, an episode alone.
void openTvAudio(BuildContext context, String pluginId, CatalogItem item,
    {List<CatalogItem> among = const []}) {
  if (item.isDir) {
    context.pushGuarded('/details/$pluginId/${Uri.encodeComponent(item.id)}',
        extra: item);
    return;
  }
  final list = tracksOf(pluginId, among);
  final at = list.indexWhere((t) => t.id == item.id);
  at < 0 || list[at].isPodcast
      ? playTvAudio(context, [AudioTrack.fromItem(pluginId, item)])
      : playTvAudio(context, list, index: at);
}

void playTvAudio(BuildContext context, List<AudioTrack> tracks,
    {int index = 0,
    bool shuffle = false,
    Duration? from,
    CatalogItem? source}) {
  if (tracks.isEmpty || !TapGuard.acquire()) return;
  final c = AudioController.instance;
  // What is playing already is shown, not started over.
  if (shuffle || c.error != null || c.track?.id != tracks[index].id) {
    playAudio(context, tracks,
        index: index, shuffle: shuffle, from: from, source: source);
  }
  openTvNowPlaying(context);
}

void openTvNowPlaying(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
      settings: const RouteSettings(name: '/audio'),
      transitionDuration: AppScale.motion(const Duration(milliseconds: 220)),
      reverseTransitionDuration:
          AppScale.motion(const Duration(milliseconds: 160)),
      pageBuilder: (_, __, ___) => const TvNowPlaying(),
      transitionsBuilder: (_, a, __, child) =>
          FadeTransition(opacity: a, child: child),
    ));

/// What the film routes show for something to listen to; null: not audio.
class TvAudioRoutes {
  TvAudioRoutes._();

  static String _typeOf(String pluginId) =>
      PluginKinds.ofId(pluginId) == MediaKind.podcast ? 'podcast' : 'music';

  static Widget? details(String pluginId, String id, Object? extra) {
    final item = extra is CatalogItem ? extra : null;
    if (!PluginKinds.isAudio(pluginId, item?.mediaType ?? '')) return null;
    if (item != null && item.isDir) return TvAudioList(pluginId, item);
    return _Launch(item == null
        ? AudioTrack(
            pluginId: pluginId, id: id, title: '', mediaType: _typeOf(pluginId))
        : AudioTrack.fromItem(pluginId, item));
  }

  static Widget? browse(String pluginId, String id, String title) =>
      PluginKinds.isAudio(pluginId)
          ? TvAudioList(
              pluginId,
              CatalogItem(
                  id: id,
                  title: title,
                  mediaType: _typeOf(pluginId),
                  isDir: true))
          : null;

  /// A phone's "Guarda su TV" and the "continue" rows come this way.
  static Widget? player(String pluginId, String id, Object? extra) {
    final x = extra is Map<String, dynamic> ? extra : const <String, dynamic>{};
    String s(String k) => x[k] is String ? x[k] as String : '';
    if (!PluginKinds.isAudio(pluginId, s('mediaType'))) return null;
    final type = s('mediaType').isEmpty ? _typeOf(pluginId) : s('mediaType');
    final podcast = type == 'podcast', from = x['seekTo'];
    return _Launch(
      AudioTrack(
          pluginId: pluginId,
          id: id,
          title: s('title'),
          subtitle: s('showTitle').isNotEmpty ? s('showTitle') : s('artist'),
          cover: s('poster'),
          mediaType: type,
          showId: podcast ? s('parentId') : ''),
      from: from is num && from > 0 ? Duration(seconds: from.toInt()) : null,
    );
  }
}

class _Launch extends StatefulWidget {
  final AudioTrack track;
  final Duration? from;
  const _Launch(this.track, {this.from});

  @override
  State<_Launch> createState() => _LaunchState();
}

class _LaunchState extends State<_Launch> {
  @override
  void initState() {
    super.initState();
    // After this frame: play() rebuilds whatever shows the player.
    WidgetsBinding.instance.addPostFrameCallback((_) => _play());
  }

  Future<void> _play() async {
    var t = widget.track;
    if (t.title.isEmpty) {
      // Only an id was known.
      try {
        final d = await getIt<MediaRepository>().getDetails(t.pluginId, t.id);
        t = AudioTrack.fromItem(t.pluginId, d.item);
      } catch (_) {}
    }
    if (!mounted) return;
    final c = AudioController.instance;
    // Opened from a card while it plays: shown, not started over.
    if (widget.from == null && c.error == null && c.track?.id == t.id) return;
    c.play([t], from: widget.from);
  }

  @override
  Widget build(BuildContext context) => const TvNowPlaying();
}

/// An album, a playlist, a podcast, an artist, a genre, the liked songs or a
/// playlist of the user's own.
class TvAudioList extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;
  const TvAudioList(this.pluginId, this.item, {super.key});

  @override
  State<TvAudioList> createState() => _TvAudioListState();
}

class _TvAudioListState extends State<TvAudioList> {
  final _play = FocusNode(), _shelves = FocusNode();
  List<CatalogItem>? _items;
  CatalogItem? _about;
  String? _error;

  String get _own => widget.item.id.startsWith(kPlaylistPrefix)
      ? widget.item.id.substring(kPlaylistPrefix.length)
      : '';
  bool get _liked => widget.item.id == kLikedId;
  // What comes from the server, read on as the list is gone through.
  ListPages? _pages;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pages?.dispose();
    _play.dispose();
    _shelves.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final id = widget.item.id;
    try {
      if (_liked) {
        _items = [
          for (final i in MyList.instance.forPlugin(widget.pluginId))
            if (i.mediaType == 'music')
              if (MyList.toCatalogItem(i) case final c when !c.isDir) c
        ];
      } else if (_own.isNotEmpty) {
        await AudioPlaylists.instance.open(_own);
        final p = AudioPlaylists.instance.find(_own);
        _items = [for (final t in p?.tracks ?? const []) t.toItem()];
      } else {
        final repo = getIt<MediaRepository>();
        // The picture and what it is about, for a page opened by id alone.
        repo.getDetails(widget.pluginId, id).then((d) {
          if (mounted) setState(() => _about = d.item);
        }, onError: (Object _) {});
        final pages = _pages ??= ListPages(widget.pluginId, id)
          ..addListener(() {
            if (mounted) setState(() => _items = _pages!.items);
          });
        await pages.first();
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = grpcMessage(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final about = _about;
    String pick(String mine, String? theirs) =>
        mine.isNotEmpty ? mine : theirs ?? '';
    final own = AudioPlaylists.instance.find(_own);
    // As "La mia lista" and the queue want it.
    final item = (CatalogItem()..mergeFromMessage(widget.item))
      ..title = pick(widget.item.title, about?.title)
      ..posterUrl = pick(widget.item.posterUrl, own?.cover ?? about?.posterUrl);
    final items = _items;
    final tracks = tracksOf(widget.pluginId, items ?? const [], show: item);
    final artist = isArtistItem(item);
    return TvFocusable(
      canRequestFocus: false,
      onEsc: () => Navigator.of(context).maybePop(),
      builder: (context, _) => CoverTint(
        url: item.posterUrl,
        builder: (_, tint, child) => DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color.lerp(tint, AppTheme.bg, .35)!, AppTheme.bg],
              stops: const [0, .7],
            ),
          ),
          child: child,
        ),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: _error != null
              ? TvMessage(_error!, onRetry: () {
                  setState(() => _error = null);
                  _load();
                })
              : items == null
                  ? Center(
                      child: PileusSpinner(
                          size: AppScale.spinnerL(context),
                          color: AppTheme.textHigh))
                  : items.isEmpty
                      ? TvMessage(_liked
                          ? 'I brani a cui metti il cuore finiscono qui.'
                          : 'Qui non c\'è ancora niente.')
                      : artist || tracks.isEmpty
                          ? _rows(context, item, items, tracks, artist)
                          : _TrackPage(
                              pluginId: widget.pluginId,
                              item: item,
                              tracks: tracks,
                              about: about?.extra['plot'] ?? '',
                              canSave: !_liked && _own.isEmpty,
                              more: _pages?.more ?? false,
                              onNearEnd: _pages?.next,
                              play: _play),
        ),
      ),
    );
  }

  // An artist (songs, albums, similar ones) or a genre (its playlists).
  Widget _rows(BuildContext context, CatalogItem item, List<CatalogItem> items,
      List<AudioTrack> tracks, bool artist) {
    double u(double px) => AppScale.space(context, px);
    void open(CatalogItem i, List<CatalogItem> among) => i.isDir
        ? openTvAudio(context, widget.pluginId, i)
        : playTvAudio(context, tracks,
            index: tracks.indexWhere((t) => t.id == i.id), source: item);
    final sections = <String, List<CatalogItem>>{};
    for (final i in items) {
      if (i.isDir) (sections[i.extra['section'] ?? ''] ??= []).add(i);
    }
    final shelves = <TvShelf>[
      if (tracks.isNotEmpty)
        TvShelf(
            id: '#songs',
            title: 'Brani popolari',
            items: items.where((i) => !i.isDir).toList(),
            onOpen: open),
      for (final e in sections.entries)
        // One long unnamed list (a genre): several rows of it.
        if (e.key.isEmpty && e.value.length > 8)
          for (var at = 0; at < e.value.length; at += 7)
            TvShelf(
                id: '#$at',
                title: at == 0 ? 'Playlist e album' : '',
                items: e.value.sublist(at, (at + 7).clamp(0, e.value.length)),
                onOpen: open)
        else
          TvShelf(
              id: e.key,
              title: e.key.isEmpty ? 'Altro' : e.key,
              items: e.value,
              onOpen: open),
    ];
    return Padding(
      padding: EdgeInsets.only(top: u(44)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: EdgeInsets.fromLTRB(u(56), 0, u(56), u(14)),
          child: Row(children: [
            if (artist) ...[
              ListCover(item, size: u(150)),
              SizedBox(width: u(30)),
            ],
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: AppTheme.textHigh,
                            fontSize: u(artist ? 58 : 46),
                            fontWeight: FontWeight.w800)),
                    if (tracks.isNotEmpty) ...[
                      SizedBox(height: u(12)),
                      _Buttons(
                          pluginId: widget.pluginId,
                          item: item,
                          tracks: tracks,
                          canSave: true,
                          play: _play,
                          onDown: _shelves.requestFocus),
                    ],
                  ]),
            ),
          ]),
        ),
        Expanded(
          child: TvShelves(
              shelves: shelves,
              entry: _shelves,
              onTop: tracks.isEmpty ? null : _play.requestFocus),
        ),
      ]),
    );
  }
}

/// Riproduci, Casuale, and the heart (or "Segui").
class _Buttons extends StatelessWidget {
  final String pluginId;
  final CatalogItem item;
  final List<AudioTrack> tracks;
  final bool canSave;
  final FocusNode play;
  final bool autofocus;
  final VoidCallback? onDown;
  const _Buttons(
      {required this.pluginId,
      required this.item,
      required this.tracks,
      required this.canSave,
      required this.play,
      this.autofocus = false,
      this.onDown});

  @override
  Widget build(BuildContext context) {
    final podcast = tracks.first.isPodcast;
    final follow = podcast || isArtistItem(item);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        if (onDown == null ||
            !isTvArrow(e) ||
            e.logicalKey != LogicalKeyboardKey.arrowDown) {
          return KeyEventResult.ignored;
        }
        onDown!();
        return KeyEventResult.handled;
      },
      child: Wrap(
          spacing: AppScale.space(context, 14),
          runSpacing: AppScale.space(context, 12),
          children: [
            TvAudioButton(
                icon: Icons.play_arrow_rounded,
                label: podcast ? 'Ultimo episodio' : 'Riproduci',
                focusNode: play,
                autofocus: autofocus,
                onTap: () => podcast
                    ? playTvAudio(context, [tracks.first])
                    : playTvAudio(context, tracks, source: item)),
            if (!podcast && tracks.length > 1)
              TvAudioButton(
                  icon: Icons.shuffle_rounded,
                  label: 'Casuale',
                  onTap: () => playTvAudio(context, tracks,
                      index:
                          DateTime.now().microsecondsSinceEpoch % tracks.length,
                      shuffle: true,
                      source: item)),
            if (canSave)
              ListenableBuilder(
                listenable: MyList.instance,
                builder: (context, _) {
                  if (!MyList.instance.supported) {
                    return const SizedBox.shrink();
                  }
                  final on = MyList.instance.contains(pluginId, item.id);
                  return TvAudioButton(
                      icon: on
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      on: on,
                      label: follow
                          ? on
                              ? 'Segui già'
                              : 'Segui'
                          : on
                              ? 'Salvato'
                              : 'Salva',
                      onTap: () => MyList.instance
                          .toggle(MyList.itemFrom(pluginId, item)));
                },
              ),
          ]),
    );
  }
}

/// Cover and buttons on the left, the songs or episodes on the right.
class _TrackPage extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;
  final List<AudioTrack> tracks;
  final String about;
  final bool canSave;

  /// Others come after [tracks]: asked for with [onNearEnd].
  final bool more;
  final VoidCallback? onNearEnd;
  final FocusNode play;
  const _TrackPage(
      {required this.pluginId,
      required this.item,
      required this.tracks,
      required this.about,
      required this.canSave,
      this.more = false,
      this.onNearEnd,
      required this.play});

  @override
  State<_TrackPage> createState() => _TrackPageState();
}

class _TrackPageState extends State<_TrackPage> {
  late final int _start = _playingAt();
  final _list = GlobalKey<TvTrackListState>();

  int _playingAt() {
    final now = AudioController.instance.track;
    final i = widget.tracks
        .indexWhere((t) => t.id == now?.id && t.pluginId == now?.pluginId);
    return i < 0 ? 0 : i;
  }

  @override
  Widget build(BuildContext context) {
    double u(double px) => AppScale.space(context, px);
    final item = widget.item, tracks = widget.tracks;
    final podcast = tracks.first.isPodcast;
    final total = tracks.fold(Duration.zero, (d, t) => d + t.duration);
    return Row(children: [
      SizedBox(
        width: u(620),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, e) {
            final down = e.logicalKey == LogicalKeyboardKey.arrowDown;
            if (!isTvArrow(e) ||
                !down && e.logicalKey != LogicalKeyboardKey.arrowRight) {
              return KeyEventResult.ignored;
            }
            // Between the buttons first, then over to the list, where it was
            // left. (↓ past the last button went to whichever song was drawn
            // right below it: the eighth, the first time.)
            final n = FocusManager.instance.primaryFocus;
            final was = n?.rect;
            final button = n?.enclosingScope?.traversalDescendants.any((o) =>
                    o != n &&
                    was != null &&
                    o.rect.left < u(620) &&
                    (down
                        ? o.rect.top >= was.bottom
                        : o.rect.left >= was.right &&
                            (o.rect.center.dy - was.center.dy).abs() <
                                was.height / 2)) ??
                false;
            if (button) return KeyEventResult.ignored;
            _list.currentState?.focus();
            return KeyEventResult.handled;
          },
          child: Padding(
            padding: EdgeInsets.fromLTRB(u(56), u(56), u(30), u(30)),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ListCover(item, size: u(380), radius: u(16)),
              SizedBox(height: u(26)),
              Text(item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: u(40),
                      height: 1.15,
                      fontWeight: FontWeight.w800)),
              SizedBox(height: u(8)),
              Text(
                  [
                    podcast
                        ? '${tracks.length}${widget.more ? '+' : ''} episodi'
                        : widget.more
                            ? '${tracks.length}+ brani'
                            : countSongs(tracks.length),
                    if (!podcast && !widget.more) formatEpisodeLength(total),
                  ].where((s) => s.isNotEmpty).join(' · '),
                  style: TextStyle(color: AppTheme.textMid, fontSize: u(23))),
              SizedBox(height: u(22)),
              _Buttons(
                  pluginId: widget.pluginId,
                  item: item,
                  tracks: tracks,
                  canSave: widget.canSave,
                  play: widget.play,
                  autofocus: true),
              if (podcast && widget.about.isNotEmpty)
                Flexible(
                  child: Padding(
                    padding: EdgeInsets.only(top: u(24)),
                    child: Text(widget.about,
                        overflow: TextOverflow.fade,
                        style: TextStyle(
                            color: AppTheme.textMid,
                            height: 1.4,
                            fontSize: u(21))),
                  ),
                ),
            ]),
          ),
        ),
      ),
      Expanded(
        child: TvTrackList(
          key: _list,
          tracks: tracks,
          start: _start,
          onLeft: widget.play.requestFocus,
          onNearEnd: widget.more ? widget.onNearEnd : null,
          onOpen: (i) => podcast
              ? playTvAudio(context, [tracks[i]])
              : playTvAudio(context, tracks, index: i, source: item),
        ),
      ),
    ]);
  }
}

/// Songs or episodes one under the other, for the D-pad.
class TvTrackList extends StatefulWidget {
  final List<AudioTrack> tracks;
  final int start;
  final ValueChanged<int> onOpen;
  final VoidCallback? onLeft;
  final VoidCallback? onPastEnd;

  /// Told as the cursor comes within ten rows of the end.
  final VoidCallback? onNearEnd;

  /// The queue: its entries can be taken out from the menu.
  final ValueChanged<int>? onRemove;
  const TvTrackList(
      {super.key,
      required this.tracks,
      required this.onOpen,
      this.start = 0,
      this.onLeft,
      this.onPastEnd,
      this.onNearEnd,
      this.onRemove});

  @override
  State<TvTrackList> createState() => TvTrackListState();
}

class TvTrackListState extends State<TvTrackList> {
  final _nodes = <int, FocusNode>{};
  ScrollController? _scroll;
  late int _i = widget.start;

  FocusNode _node(int i) => _nodes[i] ??= FocusNode();
  double get _row =>
      AppScale.space(context, 92) *
      MediaQuery.textScalerOf(context).scale(1).clamp(1, 1.6);
  double _at(int i) => (i - 3) * _row;

  @override
  void dispose() {
    _scroll?.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  void focus() => _go(_i.clamp(0, widget.tracks.length - 1));

  void _go(int i) {
    _i = i;
    if (i >= widget.tracks.length - 10) widget.onNearEnd?.call();
    final s = _scroll!;
    if (s.hasClients) {
      final to = _at(i).clamp(0.0, s.position.maxScrollExtent);
      glideTo(s, to,
          far: _row * 3,
          ms: 200,
          stride: _row,
          held: _pace.held ? _pace.interval : null);
    }
    if (_node(i).context != null) {
      _node(i).requestFocus();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node(_i).requestFocus();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  // Songs are many and low: faster than the covers.
  final _pace = HoldPace(const Duration(milliseconds: 110));

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    final step = _pace.allow(e);
    if (!isTvArrow(e)) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (!step &&
        (k == LogicalKeyboardKey.arrowDown ||
            k == LogicalKeyboardKey.arrowUp)) {
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      if (_i < widget.tracks.length - 1) {
        _go(_i + 1);
      } else if (!_pace.held) {
        widget.onPastEnd?.call();
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      if (_i > 0) _go(_i - 1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft) {
      widget.onLeft?.call();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.contextMenu) {
      if (e is KeyDownEvent && _i < widget.tracks.length) {
        final i = _i, remove = widget.onRemove;
        showTvTrackMenu(context, widget.tracks[i],
            remove: remove == null ? null : () => remove(i));
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    double u(double px) => AppScale.space(context, px);
    _scroll ??= ScrollController(
        initialScrollOffset: _at(widget.start).clamp(0, double.infinity));
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: ListView.builder(
        controller: _scroll,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(0, u(56), u(56), u(56)),
        itemExtent: _row,
        itemCount: widget.tracks.length,
        itemBuilder: (_, i) => _tile(context, i),
      ),
    );
  }

  Widget _tile(BuildContext context, int i) {
    double u(double px) => AppScale.space(context, px);
    final t = widget.tracks[i];
    final p = t.isPodcast ? AudioHistory.positions(t.pluginId)[t.id] : null;
    final facts = t.isPodcast
        ? [
            formatEpisodeDate(t.airDate),
            p?.done ?? false
                ? 'Ascoltato'
                : p != null
                    ? 'Restano ${formatEpisodeLength(p.duration - p.position)}'
                    : formatEpisodeLength(t.duration),
          ].where((s) => s.isNotEmpty).join(' · ')
        : t.subtitle;
    return TvFocusable(
      focusNode: _node(i),
      onActivate: () => widget.onOpen(i),
      onFocusChange: (on) {
        if (on) _i = i;
      },
      builder: (context, focused) =>
          ValueListenableBuilder<(AudioTrack?, String)>(
        valueListenable: AudioController.instance.nowPlaying,
        builder: (context, now, _) {
          // Two plugins may use the same id.
          final on = now.$1?.id == t.id && now.$1?.pluginId == t.pluginId;
          return Container(
            margin: EdgeInsets.symmetric(vertical: u(3)),
            padding: EdgeInsets.symmetric(horizontal: u(14)),
            decoration: BoxDecoration(
              color: focused
                  ? Colors.white.withValues(alpha: .16)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(u(10)),
            ),
            child: Row(children: [
              AudioCover(t.cover,
                  size: u(66), radius: u(6), podcast: t.isPodcast),
              SizedBox(width: u(18)),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: on ? AppTheme.primary : AppTheme.textHigh,
                              fontSize: u(24),
                              height: 1.2,
                              fontWeight: FontWeight.w700)),
                      Text(facts,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: AppTheme.textMid,
                              height: 1.25,
                              fontSize: u(20))),
                    ]),
              ),
              SizedBox(width: u(14)),
              if (on)
                PlayingBars(size: u(26))
              else if (!t.isPodcast && t.duration > Duration.zero)
                Text(formatTrackTime(t.duration),
                    style: TextStyle(color: AppTheme.textLow, fontSize: u(20))),
              // → opens the menu: said by the focused row only.
              SizedBox(
                width: u(46),
                child: focused
                    ? Icon(Icons.more_vert_rounded,
                        color: AppTheme.textHigh, size: u(30))
                    : null,
              ),
            ]),
          );
        },
      ),
    );
  }
}

/// A line of text with "Riprova", which holds the focus of its page.
class TvMessage extends StatelessWidget {
  final String text;
  final VoidCallback? onRetry;
  final FocusNode? focusNode;
  final VoidCallback? onUp, onLeft;
  const TvMessage(
    this.text, {
    super.key,
    this.onRetry,
    this.focusNode,
    this.onUp,
    this.onLeft,
  });

  @override
  Widget build(BuildContext context) {
    double u(double px) => AppScale.space(context, px);
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: u(900)),
          child: Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMid, fontSize: u(26))),
        ),
        SizedBox(height: u(26)),
        TvFocusable(
          focusNode: focusNode,
          autofocus: true,
          onActivate: onRetry ?? () => Navigator.of(context).maybePop(),
          onUp: onUp,
          onLeft: onLeft,
          builder: (context, focused) => Container(
            padding: EdgeInsets.symmetric(horizontal: u(34), vertical: u(14)),
            decoration: BoxDecoration(
                color: focused ? AppTheme.textHigh : AppTheme.surface2,
                borderRadius: BorderRadius.circular(u(40))),
            child: Text(onRetry == null ? 'Indietro' : 'Riprova',
                style: TextStyle(
                    color: focused ? AppTheme.bg : AppTheme.textHigh,
                    fontSize: u(24),
                    fontWeight: FontWeight.w700)),
          ),
        ),
      ]),
    );
  }
}

/// What is playing, beside the greeting: to be read. The side menu's "In
/// riproduzione" opens it.
class TvNowPlayingLabel extends StatelessWidget {
  final AudioTrack track;
  const TvNowPlayingLabel(this.track, {super.key});

  @override
  Widget build(BuildContext context) {
    double u(double px) => AppScale.space(context, px);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.graphic_eq_rounded, color: AppTheme.primary, size: u(28)),
      SizedBox(width: u(10)),
      ConstrainedBox(
        constraints: BoxConstraints(maxWidth: u(420)),
        child: Text(
            [track.title, track.subtitle]
                .where((s) => s.isNotEmpty)
                .join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: AppTheme.textMid, fontSize: u(22))),
      ),
    ]);
  }
}
