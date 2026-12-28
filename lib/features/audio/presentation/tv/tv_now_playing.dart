import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/pileus_spinner.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import '../../../media/my_list.dart';
import '../../audio_controller.dart';
import '../../audio_queue.dart';
import '../../audio_track.dart';
import '../../lyrics.dart';
import '../audio_motion.dart' show fadeSwitch;
import '../cover_art.dart';
import '../now_playing_screen.dart' show LyricsView;
import 'tv_audio_pages.dart' show TvMessage, TvTrackList, TvTrackListState;
import 'tv_shelves.dart';
import 'tv_track_menu.dart';

/// "In riproduzione" on a TV: the cover, the words (or the queue) beside it,
/// the bar and the buttons below. Leaving it, the music goes on.
class TvNowPlaying extends StatefulWidget {
  const TvNowPlaying({super.key});

  @override
  State<TvNowPlaying> createState() => _TvNowPlayingState();
}

class _TvNowPlayingState extends State<TvNowPlaying> {
  final _c = AudioController.instance;
  final _playFn = FocusNode(), _queueFn = FocusNode();
  // A new one each time: the old list is still there while it fades away.
  var _list = GlobalKey<TvTrackListState>();
  int _opened = 0;
  bool _queue = false;
  bool _lyrics = false;
  String _asked = '';

  @override
  void initState() {
    super.initState();
    _c.addListener(_onChanged);
    _askLyrics();
  }

  @override
  void dispose() {
    _c.removeListener(_onChanged);
    _playFn.dispose();
    _queueFn.dispose();
    super.dispose();
  }

  bool _was = false;
  void _onChanged() {
    if (!mounted) return;
    // Closed from the phone or with the stop key.
    if (_was && !_c.active) {
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).maybePop();
      }
      return;
    }
    _was = _c.active;
    _askLyrics();
    setState(() {});
  }

  void _askLyrics() {
    final t = _c.track;
    if (t == null || t.id == _asked) return;
    _was = true;
    _asked = t.id;
    _lyrics = false;
    if (t.isPodcast) return;
    fetchLyrics(t, _c.duration).then((l) {
      if (mounted && _asked == t.id && l != null) {
        setState(() => _lyrics = true);
      }
    }, onError: (Object _) {});
  }

  void _toggleQueue() {
    setState(() {
      _queue = !_queue;
      if (_queue) {
        _opened++;
        _list = GlobalKey<TvTrackListState>();
      }
    });
    if (_queue) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _list.currentState?.focus());
    }
  }

  @override
  Widget build(BuildContext context) {
    double u(double px) => AppScale.space(context, px);
    final t = _c.track;
    return TvFocusable(
      canRequestFocus: false,
      onEsc: () {
        if (_queue) {
          _toggleQueue();
          _queueFn.requestFocus();
        } else {
          Navigator.of(context).maybePop();
        }
      },
      builder: (context, _) => CoverTint(
        url: t?.cover ?? '',
        builder: (_, tint, child) => DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [tint, Color.lerp(tint, AppTheme.bg, .85)!],
            ),
          ),
          child: child,
        ),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: t == null
              ? Center(
                  child: PileusSpinner(
                      size: AppScale.spinnerL(context),
                      color: AppTheme.textHigh))
              : Padding(
                  padding: EdgeInsets.fromLTRB(u(96), u(54), u(96), u(40)),
                  child: Column(children: [
                    Expanded(child: _top(context, t)),
                    SizedBox(height: u(20)),
                    if (_c.error case final e?)
                      Padding(
                        padding: EdgeInsets.only(bottom: u(10)),
                        child: Text(e,
                            style: TextStyle(
                                color: const Color(0xFFFFB4AB),
                                fontSize: u(23))),
                      ),
                    const _TvSeek(),
                    SizedBox(height: u(14)),
                    _buttons(context, t),
                  ]),
                ),
        ),
      ),
    );
  }

  Widget _top(BuildContext context, AudioTrack t) {
    double u(double px) => AppScale.space(context, px);
    Duration ms(int n) => AppScale.motion(Duration(milliseconds: n));
    final from = t.isPodcast ? '' : _c.context;
    final words = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (from.isNotEmpty)
            Text('Da «$from»',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white70, fontSize: u(21))),
          Text(t.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: Colors.white,
                  fontSize: u(46),
                  height: 1.15,
                  fontWeight: FontWeight.w800)),
          SizedBox(height: u(6)),
          Text(
              [t.subtitle, t.albumShown]
                  .where((s) => s.isNotEmpty)
                  .join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white70, fontSize: u(28))),
        ]);
    final Widget? side = _queue
        ? KeyedSubtree(
            key: ValueKey('queue $_opened'), child: _upcoming(context))
        : _lyrics
            // The words follow the song by themselves: no focus in there.
            ? ExcludeFocus(
                key: ValueKey('words ${t.id}'), child: LyricsView(track: t))
            : t.notes.isNotEmpty
                ? Align(
                    key: ValueKey('notes ${t.id}'),
                    alignment: Alignment.centerLeft,
                    child: Text(t.notes,
                        maxLines: 14,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: Colors.white70,
                            height: 1.4,
                            fontSize: u(24))),
                  )
                : null;
    final size = u(460), column = u(620);
    return LayoutBuilder(
      builder: (context, box) => Stack(children: [
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: column,
          // The cover in the middle; it makes room when the words arrive.
          // Moved as a layer: the picture isn't laid out or decoded again.
          child: AnimatedSlide(
            offset: Offset(
                side == null ? (box.maxWidth - size) / 2 / column : 0, 0),
            duration: ms(360),
            curve: Curves.easeInOutCubic,
            child: RepaintBoundary(
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // One cover fades into the next.
                    AnimatedSwitcher(
                        duration: ms(320),
                        transitionBuilder: fadeSwitch,
                        child: FullCover(t.cover,
                            key: ValueKey(t.cover),
                            size: size,
                            radius: u(18),
                            podcast: t.isPodcast)),
                    SizedBox(height: u(26)),
                    words,
                  ]),
            ),
          ),
        ),
        Positioned(
          left: column + u(56),
          top: 0,
          bottom: 0,
          right: 0,
          child: AnimatedSwitcher(
            duration: ms(260),
            reverseDuration: ms(140),
            transitionBuilder: fadeSwitch,
            switchInCurve: AppScale.fadeCurve,
            layoutBuilder: (now, old) => Stack(fit: StackFit.expand, children: [
              ...old,
              if (now != null) now,
            ]),
            child: side ?? const SizedBox.shrink(),
          ),
        ),
      ]),
    );
  }

  Widget _upcoming(BuildContext context) {
    final next = _c.queue.upcoming;
    if (next.isEmpty) return const TvMessage('Non c\'è altro in coda.');
    return TvTrackList(
      key: _list,
      tracks: [for (final e in next) e.track],
      onLeft: _queueFn.requestFocus,
      onPastEnd: _playFn.requestFocus,
      onRemove: (i) {
        if (i < next.length) _c.removeFromQueue(next[i]);
      },
      onOpen: (i) {
        _c.jumpTo(next[i]);
        _toggleQueue();
        _playFn.requestFocus();
      },
    );
  }

  Widget _buttons(BuildContext context, AudioTrack t) {
    final q = _c.queue;
    Widget b(IconData icon, String label, VoidCallback onTap,
            {bool on = false,
            bool enabled = true,
            double size = 38,
            FocusNode? node,
            bool autofocus = false}) =>
        TvAudioButton(
            icon: icon,
            label: label,
            onTap: onTap,
            on: on,
            enabled: enabled,
            size: size,
            round: true,
            focusNode: node,
            autofocus: autofocus);
    final play = b(
        _c.error != null
            ? Icons.refresh_rounded
            : _c.playing
                ? Icons.pause_circle_filled_rounded
                : Icons.play_circle_fill_rounded,
        _c.error != null
            ? _c.elsewhere
                ? 'Riproduci qui'
                : 'Riprova'
            : _c.playing
                ? 'Pausa'
                : 'Riproduci',
        () => _c.error != null ? _c.retry(takeOver: _c.elsewhere) : _c.toggle(),
        size: 64,
        node: _playFn,
        autofocus: true);
    final heart = ListenableBuilder(
      listenable: MyList.instance,
      builder: (_, __) {
        if (!MyList.instance.supported) return const SizedBox.shrink();
        final on = MyList.instance.contains(t.pluginId, t.id);
        return b(
            on ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            on ? 'Togli dai preferiti' : 'Aggiungi ai preferiti',
            () =>
                MyList.instance.toggle(MyList.itemFrom(t.pluginId, t.toItem())),
            on: on);
      },
    );
    final more =
        b(Icons.more_vert_rounded, 'Altro', () => showTvTrackMenu(context, t));
    if (t.isPodcast) {
      const speeds = [1.0, 1.25, 1.5, 1.75, 2.0, .75];
      final at = speeds.indexOf(_c.speed);
      return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        heart,
        b(Icons.replay_rounded, 'Indietro di 15 secondi',
            () => _c.seekBy(const Duration(seconds: -15)),
            size: 46),
        play,
        b(Icons.forward_30_rounded, 'Avanti di 30 secondi',
            () => _c.seekBy(const Duration(seconds: 30)),
            size: 46),
        TvAudioButton(
            icon: Icons.speed_rounded,
            label: '${_c.speed}×'.replaceAll('.0×', '×').replaceAll('.', ','),
            onTap: () => _c.setSpeed(speeds[(at + 1) % speeds.length])),
        more,
      ]);
    }
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      heart,
      b(Icons.shuffle_rounded, 'Casuale', _c.toggleShuffle, on: q.shuffled),
      b(Icons.skip_previous_rounded, 'Precedente', _c.previous, size: 46),
      play,
      b(Icons.skip_next_rounded, 'Successivo', _c.next,
          enabled: _c.canSkipNext, size: 46),
      b(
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
      b(Icons.queue_music_rounded, _queue ? 'Chiudi la coda' : 'Coda',
          _toggleQueue,
          on: _queue, node: _queueFn),
      more,
    ]);
  }
}

/// The bar: ←/→ move it, the player follows once they stop.
class _TvSeek extends StatefulWidget {
  const _TvSeek();
  @override
  State<_TvSeek> createState() => _TvSeekState();
}

class _TvSeekState extends State<_TvSeek> {
  final _c = AudioController.instance;
  Duration? _to;
  int _steps = 0;
  Timer? _commit;

  @override
  void dispose() {
    _commit?.cancel();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    final k = e.logicalKey;
    final right = k == LogicalKeyboardKey.arrowRight;
    if (!isTvArrow(e) || !right && k != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final total = _c.duration;
    if (total <= Duration.zero) return KeyEventResult.handled;
    // Held down it goes faster: an episode lasts hours.
    _steps++;
    final by = Duration(
        seconds: _steps > 12
            ? 60
            : _steps > 5
                ? 30
                : 10);
    var to = (_to ?? _c.position) + (right ? by : -by);
    if (to < Duration.zero) to = Duration.zero;
    if (to > total) to = total;
    setState(() => _to = to);
    _commit?.cancel();
    _commit = Timer(const Duration(milliseconds: 450), () {
      _c.seek(to);
      _steps = 0;
      if (mounted) setState(() => _to = null);
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    double u(double px) => AppScale.space(context, px);
    final time = TextStyle(
        color: Colors.white70,
        fontSize: u(21),
        fontFeatures: const [FontFeature.tabularFigures()]);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: TvFocusable(
        semanticLabel: 'Posizione nel brano',
        onActivate: _c.toggle,
        builder: (context, focused) => RepaintBoundary(
          child: ListenableBuilder(
            listenable: _c.second,
            builder: (_, __) {
              final total = _c.duration, at = _to ?? _c.position;
              final f = total > Duration.zero
                  ? (at.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0)
                  : 0.0;
              return Row(children: [
                SizedBox(
                    width: u(110),
                    child: Text(formatTrackTime(at), style: time)),
                Expanded(
                  child: SizedBox(
                    height: u(30),
                    child: LayoutBuilder(
                      builder: (_, box) {
                        final h = u(focused ? 12 : 7), knob = u(26);
                        return Stack(
                            alignment: Alignment.centerLeft,
                            clipBehavior: Clip.none,
                            children: [
                              Container(
                                  height: h,
                                  decoration: BoxDecoration(
                                      color: Colors.white24,
                                      borderRadius: BorderRadius.circular(h))),
                              Container(
                                  height: h,
                                  width: box.maxWidth * f,
                                  decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(h))),
                              if (focused)
                                Positioned(
                                  left: box.maxWidth * f - knob / 2,
                                  child: Container(
                                      width: knob,
                                      height: knob,
                                      decoration: const BoxDecoration(
                                          color: Colors.white,
                                          shape: BoxShape.circle)),
                                ),
                            ]);
                      },
                    ),
                  ),
                ),
                SizedBox(
                    width: u(110),
                    child: Text(
                        total > Duration.zero
                            ? formatTrackTime(total)
                            : '--:--',
                        textAlign: TextAlign.end,
                        style: time)),
              ]);
            },
          ),
        ),
      ),
    );
  }
}
