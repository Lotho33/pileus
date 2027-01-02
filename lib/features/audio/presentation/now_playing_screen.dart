import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/motion.dart';
import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/utils/tap_guard.dart';
import '../../media/data/media_repository.dart';
import '../../media/my_list.dart';
import '../../remote/remote_cast.dart';
import '../audio_controller.dart';
import '../audio_queue.dart';
import '../audio_track.dart';
import '../lyrics.dart';
import 'audio_actions.dart';
import 'audio_host.dart';
import 'audio_motion.dart';
import 'audio_widgets.dart';
import 'cover_art.dart';
import 'episode.dart';
import 'mini_player.dart';
import 'track_tile.dart';

const _back = Duration(seconds: 15);
const _forward = Duration(seconds: 30);

/// "In riproduzione", full page, laid out as listeners know it: the cover on
/// its own colour (swipe it for the next song), title and heart, seek bar,
/// shuffle/previous/play/next/repeat, then TV, timer, lyrics and queue.
/// Scrolling down: the lyrics and the artist. Podcasts get −15/+30 s, speed
/// and the notes instead.
class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({super.key});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  final _c = AudioController.instance;
  // How far the page was pulled down past its top: let go of, it closes.
  double _pulled = 0;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onChanged);
  }

  // Closed from the notification: nothing left to show.
  void _onChanged() {
    if (!mounted) return;
    if (!_c.active) {
      final route = ModalRoute.of(context);
      if (route?.isCurrent ?? false) Navigator.of(context).pop();
      return;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _c.removeListener(_onChanged);
    super.dispose();
  }

  // Opened some other way than up from the mini player, a pull closes it.
  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical || n.depth != 0) return false;
    if (ModalRoute.of(context) is NowPlayingRoute) return false;
    if (n is ScrollStartNotification) _pulled = 0;
    if (n is OverscrollNotification &&
        n.overscroll < 0 &&
        n.dragDetails != null) {
      _pulled -= n.overscroll;
      if (_pulled > 90) {
        _pulled = double.negativeInfinity; // once
        Navigator.of(context).maybePop();
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final t = _c.track;
    if (t == null) return const Scaffold(backgroundColor: AppTheme.bg);
    final route = ModalRoute.of(context);
    return CoverTint(
      url: t.cover,
      builder: (context, tint, child) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [tint, Color.lerp(tint, AppTheme.bg, .8)!],
          ),
        ),
        child: child,
      ),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: LayoutBuilder(
                builder: (context, box) =>
                    NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  child: ListView(
                    // At the top the page itself follows the finger down, and
                    // closes.
                    physics: route is NowPlayingRoute
                        ? PullToClosePhysics(
                            route: route,
                            height: MediaQuery.sizeOf(context).height)
                        : const AlwaysScrollableScrollPhysics(
                            parent: ClampingScrollPhysics()),
                    children: [
                      SizedBox(
                        // The top of the lyrics card peeks from below.
                        height: math.max(
                            box.maxHeight - (t.isPodcast ? 0 : 26), 420),
                        child: _main(t),
                      ),
                      if (!t.isPodcast) ...[
                        _LyricsCard(key: ValueKey('l${t.id}'), track: t),
                        if (t.artistId.isNotEmpty)
                          _ArtistCard(key: ValueKey(t.artistId), track: t),
                        const SizedBox(height: 24),
                      ] else if (t.notes.isNotEmpty)
                        _NotesCard(t),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _main(AudioTrack t) => Column(children: [
        _top(t),
        Expanded(child: _CoverPager(track: t)),
        _title(t),
        if (_c.error != null) _errorRow(),
        const SeekRow(),
        t.isPodcast ? _podcastControls() : _musicControls(),
        _bottomRow(t),
        const SizedBox(height: 10),
      ]);

  Widget _top(AudioTrack t) {
    final from = t.isPodcast ? t.subtitle : _c.context;
    final source = t.isPodcast
        ? t.showId.isEmpty
            ? null
            : showItem(t)
        : _c.source;
    return Row(children: [
      IconButton(
        onPressed: () => Navigator.of(context).maybePop(),
        tooltip: 'Chiudi',
        icon: const Icon(Icons.keyboard_arrow_down_rounded,
            color: AppTheme.textHigh, size: 32),
      ),
      Expanded(
        // Back to the playlist, album or show it plays from.
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: source == null
              ? null
              : () => openAudioItem(context, t.pluginId, source),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(from.isEmpty ? 'In riproduzione' : 'IN RIPRODUZIONE DA',
                maxLines: 1,
                style: TextStyle(
                    color: AppTheme.textMid,
                    fontSize: from.isEmpty ? 13 : 10.5,
                    letterSpacing: from.isEmpty ? 0 : .8,
                    fontWeight: FontWeight.w600)),
            if (from.isNotEmpty)
              Text(from,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 13,
                      fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
      IconButton(
        onPressed: () => showTrackSheet(context, t),
        tooltip: 'Altro',
        icon: const Icon(Icons.more_vert_rounded, color: AppTheme.textHigh),
      ),
    ]);
  }

  Widget _title(AudioTrack t) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 12, 4),
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // The title leads to the album (or the episode), the name below
              // to the artist (or the show).
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => t.isPodcast
                    ? pushAudioPage(context, EpisodeScreen(t))
                    : openAlbumOf(context, t),
                child: Text(t.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppTheme.textHigh,
                        fontSize: 21,
                        height: 1.2,
                        fontWeight: FontWeight.w800)),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: (t.isPodcast ? t.showId : t.artistId).isEmpty
                    ? null
                    : () => openAudioItem(context, t.pluginId,
                        t.isPodcast ? showItem(t) : artistItem(t)),
                child: Padding(
                  padding: const EdgeInsets.only(top: 3, bottom: 4),
                  child: Text(t.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: AppTheme.textMid, fontSize: 15.5)),
                ),
              ),
              if (t.albumShown.isNotEmpty)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => openAlbumOf(context, t),
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(t.albumShown,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AppTheme.textLow, fontSize: 13)),
                  ),
                ),
            ]),
          ),
          FavouriteButton(track: t),
        ]),
      );

  Widget _errorRow() => Padding(
        padding: const EdgeInsets.fromLTRB(24, 4, 16, 0),
        child: Row(children: [
          Expanded(
            child: Text(_c.error!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFFF6B6B), fontSize: 13)),
          ),
          TextButton(
            onPressed: () => _c.retry(takeOver: _c.elsewhere),
            child: Text(_c.elsewhere ? 'Riproduci qui' : 'Riprova'),
          ),
        ]),
      );

  Widget _icon(IconData icon, String tip, VoidCallback? onTap,
          {bool on = false, double size = 26}) =>
      IconButton(
        onPressed: onTap,
        tooltip: tip,
        iconSize: size,
        color: on ? AppTheme.primary : AppTheme.textHigh,
        disabledColor: AppTheme.textLow,
        icon: Icon(icon),
      );

  Widget _musicControls() {
    final q = _c.queue;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        _icon(Icons.shuffle_rounded, 'Casuale', _c.toggleShuffle,
            on: q.shuffled),
        _icon(Icons.skip_previous_rounded, 'Precedente', _c.previous, size: 38),
        const PlayPauseButton(size: 38, filled: true),
        _icon(Icons.skip_next_rounded, 'Successivo',
            _c.canSkipNext ? _c.next : null,
            size: 38),
        _icon(
            q.repeat == AudioRepeat.one
                ? Icons.repeat_one_rounded
                : Icons.repeat_rounded,
            switch (q.repeat) {
              AudioRepeat.off => 'Ripeti: no',
              AudioRepeat.all => 'Ripeti: tutto',
              AudioRepeat.one => 'Ripeti: questo brano',
            },
            _c.cycleRepeat,
            on: q.repeat != AudioRepeat.off),
      ]),
    );
  }

  Widget _podcastControls() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          // The arrow alone: Material has no "15" glyph.
          Stack(alignment: Alignment.center, children: [
            _icon(Icons.replay_rounded, 'Indietro di 15 secondi',
                () => _c.seekBy(-_back),
                size: 42),
            const IgnorePointer(
              child: Padding(
                padding: EdgeInsets.only(top: 5),
                child: Text('15',
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                        color: AppTheme.textHigh,
                        fontSize: 11,
                        fontWeight: FontWeight.w800)),
              ),
            ),
          ]),
          const PlayPauseButton(size: 38, filled: true),
          _icon(Icons.forward_30_rounded, 'Avanti di 30 secondi',
              () => _c.seekBy(_forward),
              size: 42),
        ]),
      );

  Widget _bottomRow(AudioTrack t) {
    final sleeping = _c.sleepAt != null || _c.sleepAtEnd;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        ValueListenableBuilder<RemoteTarget?>(
          valueListenable: RemoteCast.instance.target,
          builder: (context, tv, _) => _icon(
              tv == null
                  ? Icons.speaker_group_outlined
                  : Icons.cast_connected_rounded,
              'Dispositivi',
              () => GoRouter.of(context).push('/remote'),
              on: tv != null,
              size: 23),
        ),
        if (t.isPodcast)
          TextButton(
            onPressed: () => showSpeedSheet(context),
            child: Text(speedLabel(_c.speed),
                style: TextStyle(
                    color: _c.speed == 1 ? AppTheme.textHigh : AppTheme.primary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700)),
          )
        else
          _icon(Icons.lyrics_outlined, 'Testo', () => _openLyrics(context, t),
              size: 23),
        _icon(Icons.bedtime_outlined, 'Timer di spegnimento',
            () => showSleepSheet(context),
            on: sleeping, size: 23),
        _icon(Icons.queue_music_rounded, 'Coda', _queueSheet, size: 25),
      ]),
    );
  }

  void _queueSheet() => showModalBottomSheet<void>(
        context: context,
        backgroundColor: AppTheme.surface,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheet) => SizedBox(
          height: MediaQuery.sizeOf(sheet).height * .7,
          child: const QueueList(),
        ),
      );
}

void _choices(BuildContext context, String title,
    List<(String, bool, VoidCallback)> options) {
  showAudioSheet(
    context,
    builder: (sheet) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(title,
              style: const TextStyle(
                  color: AppTheme.textHigh,
                  fontSize: 16,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final (label, on, run) in options)
            ListTile(
              title:
                  Text(label, style: const TextStyle(color: AppTheme.textHigh)),
              trailing: on
                  ? const Icon(Icons.check_rounded, color: AppTheme.primary)
                  : null,
              onTap: () {
                Navigator.of(sheet).pop();
                run();
              },
            ),
        ]),
      ),
    ),
  );
}

void showSpeedSheet(BuildContext context) => _choices(context, 'Velocità', [
      for (final v in const [
        .5,
        .8,
        1.0,
        1.1,
        1.2,
        1.3,
        1.5,
        1.8,
        2.0,
        2.5,
        3.0
      ])
        (
          speedLabel(v),
          AudioController.instance.speed == v,
          () => AudioController.instance.setSpeed(v)
        ),
      if (AudioController.canSkipSilence)
        (
          'Accorcia i silenzi',
          AudioController.instance.skipSilence,
          () => AudioController.instance
              .setSkipSilence(!AudioController.instance.skipSilence)
        ),
    ]);

void showSleepSheet(BuildContext context) =>
    _choices(context, 'Timer di spegnimento', [
      for (final m in const [5, 10, 15, 30, 45, 60])
        (
          '$m minuti',
          false,
          () => AudioController.instance.sleep(Duration(minutes: m))
        ),
      (
        AudioController.instance.track?.isPodcast ?? false
            ? 'Alla fine dell\'episodio'
            : 'Alla fine del brano',
        AudioController.instance.sleepAtEnd,
        () => AudioController.instance.sleep(null)
      ),
      if (AudioController.instance.sleepAt != null ||
          AudioController.instance.sleepAtEnd)
        (
          AudioController.instance.sleepAt == null
              ? 'Disattiva'
              : 'Disattiva (mancano ${math.max(1, (AudioController.instance.sleepAt!.difference(DateTime.now()).inSeconds / 60).ceil())} min)',
          false,
          AudioController.instance.cancelSleep
        ),
    ]);

/// "1×", "1,5×".
String speedLabel(double v) =>
    '${v == v.roundToDouble() ? v.round() : '$v'.replaceAll('.', ',')}×';

/// The heart, here and in the mini player.
class FavouriteButton extends StatelessWidget {
  final AudioTrack track;
  final double size;

  /// As close to its neighbours as the computer's other buttons.
  final bool compact;
  const FavouriteButton(
      {super.key, required this.track, this.size = 28, this.compact = false});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: MyList.instance,
        builder: (context, _) {
          if (!MyList.instance.supported) return const SizedBox.shrink();
          final on = MyList.instance.contains(track.pluginId, track.id);
          return IconButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              toggleFavourite(ScaffoldMessenger.of(context), track.pluginId,
                  track.toItem());
            },
            tooltip: on ? 'Togli dai preferiti' : 'Aggiungi ai preferiti',
            visualDensity: compact ? VisualDensity.compact : null,
            iconSize: size,
            icon: PopIcon(
                on ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                color: on ? AppTheme.primary : AppTheme.textHigh,
                size: size),
          );
        },
      );
}

/// The cover playing, between those before and after it: a swipe changes
/// song. An episode stands alone, it is not flicked away by mistake.
class _CoverPager extends StatefulWidget {
  final AudioTrack track;
  const _CoverPager({required this.track});

  @override
  State<_CoverPager> createState() => _CoverPagerState();
}

class _CoverPagerState extends State<_CoverPager> {
  final _c = AudioController.instance;
  late final _pages = PageController(initialPage: math.max(0, _c.queue.index));
  late QueueEntry? _shown = _c.queue.current;

  @override
  void didUpdateWidget(_CoverPager old) {
    super.didUpdateWidget(old);
    // Changed from outside (a button, the end of the song, a shuffle):
    // after this build, when the pages of a new queue are there.
    if (_c.queue.current == _shown && _page == _c.queue.index) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pages.hasClients) return;
      final to = _c.queue.index;
      if (to < 0 || _page == to) return;
      final near = (to - _page).abs() == 1 && _shown != _c.queue.current;
      _shown = _c.queue.current;
      if (near && !MediaQuery.disableAnimationsOf(context)) {
        _pages.animateToPage(to,
            duration: motionDuration(const Duration(milliseconds: 280)),
            curve: Curves.easeOutCubic);
      } else {
        _pages.jumpToPage(to);
      }
    });
  }

  int get _page => _pages.hasClients && _pages.position.haveDimensions
      ? _pages.page!.round()
      : _pages.initialPage;

  void _onPage(int i) {
    final e = _c.queue.entries;
    if (i >= e.length || e[i] == _c.queue.current) return;
    _shown = e[i];
    _c.jumpTo(e[i]);
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget cover(AudioTrack t) => LayoutBuilder(
          builder: (_, box) => Center(
            child: FullCover(t.cover,
                size: math.max(
                    80, math.min(box.maxWidth - 48, box.maxHeight - 24)),
                podcast: t.isPodcast),
          ),
        );
    if (widget.track.isPodcast) return cover(widget.track);
    final entries = _c.queue.entries;
    return PageView.builder(
      controller: _pages,
      itemCount: entries.length,
      onPageChanged: _onPage,
      itemBuilder: (_, i) => cover(entries[i].track),
    );
  }
}

class _Card extends StatelessWidget {
  final Color color;
  final VoidCallback? onTap;
  final Widget child;
  const _Card({required this.color, required this.child, this.onTap});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
        child: Material(
          color: color,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: onTap, child: child),
        ),
      );
}

const _cardTitle = TextStyle(
    color: AppTheme.textHigh, fontSize: 16, fontWeight: FontWeight.w800);

/// The next lines of the song, following it; the whole text on tap. Not
/// there for a song without lyrics.
class _LyricsCard extends StatefulWidget {
  final AudioTrack track;
  const _LyricsCard({super.key, required this.track});

  @override
  State<_LyricsCard> createState() => _LyricsCardState();
}

class _LyricsCardState extends State<_LyricsCard> {
  final _c = AudioController.instance;
  Lyrics? _lyrics;
  int _line = -1;
  StreamSubscription<Duration>? _sub;

  @override
  void initState() {
    super.initState();
    fetchLyrics(widget.track, _c.duration).then((l) {
      if (!mounted || l == null) return;
      setState(() => _lyrics = l);
      if (l.synced) {
        _follow();
        _sub = _c.positionStream.listen((_) => _follow());
      }
    }, onError: (Object _) {});
  }

  void _follow() {
    final i = _lyrics!.lineAt(_c.position);
    if (mounted && i != _line) setState(() => _line = i);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = _lyrics;
    if (l == null) return const SizedBox.shrink();
    final first = math.max(0, math.min(_line, l.lines.length - 5));
    return CoverTint(
      url: widget.track.cover,
      builder: (context, tint, child) => _Card(
          color: HSLColor.fromColor(tint).withLightness(.34).toColor(),
          onTap: () => _openLyrics(context, widget.track),
          child: child!),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Expanded(child: Text('Testo', style: _cardTitle)),
            Icon(Icons.open_in_full_rounded,
                size: 18, color: AppTheme.textHigh),
          ]),
          const SizedBox(height: 12),
          for (var i = first; i < math.min(first + 5, l.lines.length); i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Text(l.lines[i].text.isEmpty ? '♪' : l.lines[i].text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: !l.synced || i <= _line
                          ? Colors.white
                          : Colors.white54,
                      fontSize: 19,
                      height: 1.25,
                      fontWeight: FontWeight.w800)),
            ),
        ]),
      ),
    );
  }
}

class _ArtistCard extends StatefulWidget {
  final AudioTrack track;
  const _ArtistCard({super.key, required this.track});

  @override
  State<_ArtistCard> createState() => _ArtistCardState();
}

class _ArtistCardState extends State<_ArtistCard> {
  CatalogItem? _about;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await getIt<MediaRepository>()
          .getDetails(widget.track.pluginId, widget.track.artistId);
      if (mounted) setState(() => _about = d.item);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final a = _about;
    if (a == null || a.title.isEmpty) return const SizedBox.shrink();
    final id = a.extra['artist_id'] ?? '';
    final listeners = a.extra['listeners'] ?? '';
    final bio = a.extra['plot'] ?? '';
    final item = CatalogItem(
        id: id.isNotEmpty ? id : widget.track.artistId,
        title: a.title,
        posterUrl: a.posterUrl,
        mediaType: 'music',
        isDir: true,
        extra: {'kind': 'artist'}.entries);
    return _Card(
      color: AppTheme.surface2,
      onTap: () => openAudioItem(context, widget.track.pluginId, item),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (a.posterUrl.isNotEmpty)
          LayoutBuilder(
            builder: (_, box) => SizedBox(
              height: 200,
              width: box.maxWidth,
              child: FittedBox(
                  fit: BoxFit.cover,
                  clipBehavior: Clip.hardEdge,
                  child: FullCover(a.posterUrl, size: box.maxWidth, radius: 0)),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 14, 16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Informazioni sull\'artista',
                style: TextStyle(color: AppTheme.textMid, fontSize: 12.5)),
            Row(children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(a.title, style: _cardTitle),
                      if (listeners.isNotEmpty)
                        Text(listeners,
                            style: const TextStyle(
                                color: AppTheme.textMid, fontSize: 13)),
                    ]),
              ),
              SaveButton(
                  pluginId: widget.track.pluginId, item: item, follow: true),
            ]),
            if (bio.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(bio,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: AppTheme.textMid, fontSize: 13, height: 1.45)),
            ],
          ]),
        ),
      ]),
    );
  }
}

class _NotesCard extends StatelessWidget {
  final AudioTrack track;
  const _NotesCard(this.track);

  @override
  Widget build(BuildContext context) => _Card(
        color: Colors.black26,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('In questo episodio', style: _cardTitle),
            if (track.airDate.isNotEmpty)
              Text(formatEpisodeDate(track.airDate),
                  style:
                      const TextStyle(color: AppTheme.textMid, fontSize: 12.5)),
            const SizedBox(height: 8),
            EpisodeNotes(track: track, notes: track.notes),
          ]),
        ),
      );
}

void _openLyrics(BuildContext context, AudioTrack t) {
  if (!TapGuard.acquire()) return;
  Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true, builder: (_) => const _LyricsPage()));
}

/// The lyrics over the whole page, of whatever is playing.
class _LyricsPage extends StatelessWidget {
  const _LyricsPage();

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final t = c.track;
        if (t == null) return const Scaffold(backgroundColor: AppTheme.bg);
        return CoverTint(
          url: t.cover,
          builder: (context, tint, child) => ColoredBox(
            color: HSLColor.fromColor(tint).withLightness(.3).toColor(),
            child: child,
          ),
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: SafeArea(
              child: Column(children: [
                Row(children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    tooltip: 'Chiudi',
                    icon: const Icon(Icons.keyboard_arrow_down_rounded,
                        color: Colors.white, size: 32),
                  ),
                  Expanded(
                    child: Column(children: [
                      Text(t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700)),
                      Text(t.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 12.5)),
                    ]),
                  ),
                  const SizedBox(width: 48),
                ]),
                Expanded(child: LyricsView(key: ValueKey(t.id), track: t)),
                const SeekRow(),
                const PlayPauseButton(size: 36, filled: true),
                const SizedBox(height: 14),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// Where the song is, to drag. [inline]: the times at its sides, for the
/// computer's player bar, instead of below.
class SeekRow extends StatefulWidget {
  final bool inline;
  const SeekRow({super.key, this.inline = false});

  @override
  State<SeekRow> createState() => _SeekRowState();
}

class _SeekRowState extends State<SeekRow> {
  // Where the finger is; the player is told only on release.
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    return RepaintBoundary(
        child: ListenableBuilder(
      listenable: c.second,
      builder: (context, _) {
        final total = c.duration;
        final max = total.inMilliseconds.toDouble();
        final at =
            (_drag ?? c.position.inMilliseconds.toDouble()).clamp(0.0, max);
        const time = TextStyle(color: AppTheme.textMid, fontSize: 12);
        final slider = SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            overlayShape: widget.inline
                ? const RoundSliderOverlayShape(overlayRadius: 12)
                : null,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            activeTrackColor: AppTheme.textHigh,
            inactiveTrackColor: AppTheme.textLow.withValues(alpha: .35),
            thumbColor: AppTheme.textHigh,
          ),
          child: Slider(
            max: max > 0 ? max : 1,
            value: max > 0 ? at : 0,
            semanticFormatterCallback: (v) =>
                formatTrackTime(Duration(milliseconds: v.round())),
            onChanged: max > 0 ? (v) => setState(() => _drag = v) : null,
            onChangeEnd: (v) {
              c.seek(Duration(milliseconds: v.round()));
              setState(() => _drag = null);
            },
          ),
        );
        final done = Text(formatTrackTime(Duration(milliseconds: at.round())),
            style: time);
        final whole =
            Text(max > 0 ? formatTrackTime(total) : '--:--', style: time);
        if (widget.inline) {
          return Row(children: [done, Expanded(child: slider), whole]);
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(children: [
            slider,
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(children: [
                done,
                const Spacer(),
                whole,
              ]),
            ),
          ]),
        );
      },
    ));
  }
}

/// What comes next: first what was queued by hand, then the rest of the
/// album or playlist.
class QueueList extends StatelessWidget {
  const QueueList({super.key});

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final now = c.track;
        if (now == null) return const SizedBox.shrink();
        final next = c.queue.upcoming;
        final mine = next.takeWhile((e) => e.queued).length;
        Widget label(String s, {Widget? action}) => SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
                child: Row(children: [
                  Expanded(
                    child: Text(s,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AppTheme.textHigh,
                            fontSize: 15,
                            fontWeight: FontWeight.w700)),
                  ),
                  if (action != null) action,
                ]),
              ),
            );
        return CustomScrollView(slivers: [
          label('In riproduzione'),
          SliverToBoxAdapter(child: TrackTile(track: now)),
          if (mine > 0) ...[
            label('In coda',
                action: TextButton(
                    onPressed: c.clearQueued, child: const Text('Svuota'))),
            _rows(c, next, 0, mine),
          ],
          if (next.length > mine)
            label(c.context.isEmpty ? 'Prossimi' : 'Prossimi da: ${c.context}')
          else if (next.isEmpty)
            label('La coda finisce qui'),
          _rows(c, next, mine, next.length),
          if (!now.isPodcast)
            SliverToBoxAdapter(
              child: SwitchListTile(
                dense: true,
                title: const Text('Riproduzione automatica',
                    style: TextStyle(color: AppTheme.textHigh, fontSize: 14)),
                subtitle: const Text('Brani simili quando la coda finisce',
                    style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
                value: c.autoplay,
                onChanged: c.setAutoplay,
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 20)),
        ]);
      },
    );
  }

  Widget _rows(AudioController c, List<QueueEntry> next, int from, int to) =>
      SliverReorderableList(
        itemCount: to - from,
        onReorderStart: (_) => HapticFeedback.mediumImpact(),
        onReorderItem: (a, b) => c.moveUpcoming(from + a, from + b),
        itemBuilder: (context, i) {
          final e = next[from + i];
          return Dismissible(
            key: ObjectKey(e),
            direction: DismissDirection.endToStart,
            background: const ColoredBox(
              color: Color(0xFFB3261E),
              child: Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: EdgeInsets.only(right: 20),
                  child: Icon(Icons.delete_outline, color: Colors.white),
                ),
              ),
            ),
            onDismissed: (_) => c.removeFromQueue(e),
            child: Material(
              color: AppTheme.surface,
              child: Row(children: [
                Expanded(
                  child: TrackTile(track: e.track, onTap: () => c.jumpTo(e)),
                ),
                // No sideways flick with a mouse: a cross.
                if (AudioPageHost.of(context) != null)
                  IconButton(
                      onPressed: () => c.removeFromQueue(e),
                      tooltip: 'Togli dalla coda',
                      iconSize: 18,
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close_rounded,
                          color: AppTheme.textLow)),
                ReorderableDragStartListener(
                  index: i,
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Icon(Icons.drag_handle_rounded,
                        color: AppTheme.textLow),
                  ),
                ),
              ]),
            ),
          );
        },
      );
}

/// The words, following the song when they carry the timing: the line being
/// sung is lit and kept in view, tapping one jumps there.
class LyricsView extends StatefulWidget {
  final AudioTrack track;
  final double size;
  const LyricsView({super.key, required this.track, this.size = 24});

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final _c = AudioController.instance;
  late Future<Lyrics?> _future;
  Lyrics? _lyrics;
  List<GlobalKey> _keys = const [];
  int _line = -1;
  StreamSubscription<Duration>? _sub;
  // Scrolled by hand: don't pull the page back right away.
  DateTime _touched = DateTime(0);

  @override
  void initState() {
    super.initState();
    _load();
    _sub = _c.positionStream.listen((_) => _follow());
  }

  void _load() {
    _future = fetchLyrics(widget.track, _c.duration);
    _future.then((l) {
      if (!mounted || l == null) return;
      setState(() {
        _lyrics = l;
        _keys = [for (final _ in l.lines) GlobalKey()];
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
    }, onError: (Object _) {});
  }

  void _follow() {
    final l = _lyrics;
    if (!mounted || l == null || !l.synced) return;
    final i = l.lineAt(_c.position);
    if (i == _line) return;
    setState(() => _line = i);
    if (i < 0 ||
        DateTime.now().difference(_touched) < const Duration(seconds: 4)) {
      return;
    }
    final target = _keys[i].currentContext;
    if (target != null) {
      Scrollable.ensureVisible(target,
          alignment: .4,
          duration: motionDuration(const Duration(milliseconds: 350)),
          curve: Curves.easeOut);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = _lyrics;
    if (l == null) {
      return FutureBuilder<Lyrics?>(
        future: _future,
        builder: (context, s) {
          if (s.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(
                  s.hasError
                      ? 'Testo non caricato'
                      : 'Nessun testo per questo brano',
                  style: const TextStyle(color: AppTheme.textMid)),
              if (s.hasError)
                TextButton(
                    onPressed: () => setState(_load),
                    child: const Text('Riprova')),
            ]),
          );
        },
      );
    }
    return NotificationListener<ScrollStartNotification>(
      onNotification: (n) {
        if (n.dragDetails != null) _touched = DateTime.now();
        return false;
      },
      // Every line is laid out (a song has some fifty): ensureVisible needs
      // the one it goes to.
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 120),
        // Its own layer: following the song moves it, without repainting it.
        child: RepaintBoundary(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (var i = 0; i < l.lines.length; i++)
            GestureDetector(
              key: _keys[i],
              behavior: HitTestBehavior.opaque,
              onTap:
                  l.lines[i].at == null ? null : () => _c.seek(l.lines[i].at!),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: AnimatedDefaultTextStyle(
                  duration: AppScale.motion(const Duration(milliseconds: 250)),
                  style: TextStyle(
                    // It replaces the page's style: without a font, Roboto.
                    fontFamily: AppTheme.bodyFont,
                    fontFamilyFallback: AppTheme.fontFallback,
                    fontSize: l.synced ? widget.size : widget.size * 17 / 24,
                    height: 1.3,
                    fontWeight: l.synced ? FontWeight.w800 : FontWeight.w500,
                    // Sung already, now, or still to come.
                    color:
                        !l.synced || i <= _line ? Colors.white : Colors.white38,
                  ),
                  child: Text(l.lines[i].text.isEmpty && l.synced
                      ? '♪'
                      : l.lines[i].text),
                ),
              ),
            ),
        ])),
      ),
    );
  }
}
