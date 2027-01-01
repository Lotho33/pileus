import 'dart:math' as math;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../../core/motion.dart';
import '../../../core/theme/app_theme.dart';
import '../audio_controller.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
import 'audio_host.dart';
import 'audio_motion.dart';
import 'cover_art.dart';
import 'now_playing_screen.dart' show FavouriteButton;
import 'track_tile.dart';

/// What is playing, a card over the bottom of every page: tap or pull up for
/// the full page, swipe sideways for another song, down to close. Takes no
/// room when nothing plays.
class MiniPlayer extends StatefulWidget {
  /// true when nothing sits below it (no navigation bar).
  final bool bottomInset;
  const MiniPlayer({super.key, this.bottomInset = false});

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> with TickerProviderStateMixin {
  final _c = AudioController.instance;
  final _size = GlobalKey();
  late bool _active = _c.active;
  // How much of the card is gone: 0 all there, 1 closed. The page takes the
  // room it leaves as it goes. Below 0: the finger is pulling it up.
  late final _gone =
      AnimationController.unbounded(vsync: this, value: _active ? 0 : 1);
  // The words of the card, sideways.
  late final _x = AnimationController.unbounded(vsync: this, value: 0);
  // The card as last drawn: what goes away once nothing plays any more.
  Widget? _shown;
  double _progress = 0;
  // The finger's speed downwards, when it was the finger to close it.
  double _speed = 0;

  @override
  void initState() {
    super.initState();
    _c.addListener(_sync);
  }

  @override
  void dispose() {
    _c.removeListener(_sync);
    _gone.dispose();
    _x.dispose();
    super.dispose();
  }

  // Under another page nothing is seen moving: it's there or it isn't.
  bool get _still =>
      !uiAnimations ||
      MediaQuery.disableAnimationsOf(context) ||
      !TickerMode.getValuesNotifier(context).value.enabled;

  double get _height => _size.currentContext?.size?.height ?? 0;

  void _sync() {
    if (!mounted || _c.active == _active) return;
    _active = _c.active;
    _active ? _to(_gone, 0, 220) : _leave();
  }

  /// Out, on at the speed the finger left it.
  Future<void> _leave() async {
    final left = (1 - _gone.value.clamp(0.0, 1.0)) * _height;
    final speed = _speed;
    _speed = 0;
    if (_still || left <= 0) {
      _gone.value = 1;
    } else {
      if (_gone.value < 0) _gone.value = 0;
      // Curves.decelerate starts at twice its average speed.
      final ms = speed > 0 ? (2000 * left / speed).clamp(60, 220) : 220;
      await _gone.animateTo(1,
          duration: Duration(milliseconds: ms.round()),
          curve: Curves.decelerate);
    }
    // Another song may have brought it back meanwhile.
    if (mounted && !_active) {
      _x.value = 0;
      setState(() => _shown = null);
    }
  }

  Future<void> _to(AnimationController a, double v, int ms) async {
    if (a.value == v && !a.isAnimating) return;
    if (_still) {
      a.value = v;
      return;
    }
    await a.animateTo(v,
        duration: Duration(milliseconds: ms), curve: Curves.easeOutCubic);
  }

  void _drag(double dy) {
    final h = _height;
    if (_active && h > 0) _gone.value = math.min(1, _gone.value + dy / h);
  }

  void _releaseDown(double velocity) {
    if (!_active) return;
    final y = _gone.value * _height;
    if (velocity < -200 || y < -24) {
      _back(0);
      openNowPlaying(context);
    } else if (velocity > 350 || y > 36) {
      _speed = velocity;
      _c.stop(); // and [_sync] takes it away
    } else {
      _back(velocity);
    }
  }

  /// Up in its place again.
  void _back(double velocity) {
    if (!_active) return;
    if (_still || _gone.value <= 0) {
      _gone.value = 0;
      return;
    }
    _gone.animateWith(SpringSimulation(
        SpringDescription.withDampingRatio(mass: 1, stiffness: 500),
        _gone.value,
        0,
        velocity / _height,
        snapToEnd: true));
  }

  Future<void> _releaseSide(double velocity, double width) async {
    final x = _x.value;
    final left = velocity < -250 || velocity <= 250 && x < -width * .3;
    final right = velocity > 250 || velocity >= -250 && x > width * .3;
    if (left ? !_c.canSkipNext : !right || _c.queue.previous == null) {
      _to(_x, 0, 200);
      return;
    }
    // Out on one side, the other song in from the other.
    await _to(_x, left ? -width : width, 110);
    if (!mounted) return;
    left ? _c.next() : _c.previousTrack();
    _x.value = left ? width * .5 : -width * .5;
    _to(_x, 0, 200);
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: widget.bottomInset ? AppTheme.bg : AppTheme.surface,
        child: ListenableBuilder(
          listenable: _c,
          builder: (context, _) {
            final t = _c.track;
            if (t != null) _shown = _bar(context, t);
            final shown = _shown;
            if (shown == null) return const SizedBox(width: double.infinity);
            return ClipRect(
              child: AnimatedBuilder(
                animation: _gone,
                builder: (_, child) => Align(
                    alignment: Alignment.topCenter,
                    heightFactor: 1 - _gone.value.clamp(0.0, 1.0),
                    child: child),
                child: IgnorePointer(
                  key: _size,
                  ignoring: t == null,
                  child: RepaintBoundary(child: shown),
                ),
              ),
            );
          },
        ),
      );

  Widget _bar(BuildContext context, AudioTrack t) {
    final bar = GestureDetector(
      onVerticalDragUpdate: (d) => _drag(d.delta.dy),
      onVerticalDragEnd: (d) => _releaseDown(d.primaryVelocity ?? 0),
      onVerticalDragCancel: () => _back(0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
        child: CoverTint(
          url: t.cover,
          builder: (_, tint, child) => Material(
            color: tint,
            borderRadius: BorderRadius.circular(10),
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
          child: _card(context, t),
        ),
      ),
    );
    return widget.bottomInset ? SafeArea(top: false, child: bar) : bar;
  }

  Widget _card(BuildContext context, AudioTrack t) => InkWell(
        onTap: () => openNowPlaying(context),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 7, 2, 6),
            child: Row(children: [
              AudioCover(t.cover, size: 42, radius: 5, podcast: t.isPodcast),
              const SizedBox(width: 11),
              Expanded(child: _words(t)),
              if (t.isPodcast)
                IconButton(
                  onPressed: () => _c.seekBy(const Duration(seconds: 30)),
                  tooltip: 'Avanti di 30 secondi',
                  icon:
                      const Icon(Icons.forward_30_rounded, color: Colors.white),
                )
              else
                FavouriteButton(track: t, size: 23),
              const PlayPauseButton(size: 30),
              if (!t.isPodcast)
                IconButton(
                  onPressed: _c.canSkipNext ? _c.next : null,
                  tooltip: 'Successivo',
                  disabledColor: Colors.white38,
                  color: Colors.white,
                  icon: const Icon(Icons.skip_next_rounded),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: RepaintBoundary(
                child: ListenableBuilder(
              listenable: _c.second,
              builder: (_, __) {
                final total = _c.duration.inMilliseconds;
                // Closed, it goes away as it was, not emptied.
                if (_c.active) {
                  _progress = total > 0
                      ? (_c.position.inMilliseconds / total).clamp(0.0, 1.0)
                      : 0;
                }
                return LinearProgressIndicator(
                  value: _progress,
                  minHeight: 2,
                  borderRadius: BorderRadius.circular(2),
                  backgroundColor: Colors.white24,
                  color: Colors.white,
                );
              },
            )),
          ),
        ]),
      );

  Widget _words(AudioTrack t) {
    final words = SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(t.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700)),
          Text(_c.error ?? t.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: _c.error == null
                      ? Colors.white70
                      : const Color(0xFFFFB4AB),
                  fontSize: 12)),
        ],
      ),
    );
    // An episode is not flicked away by mistake.
    if (t.isPodcast) return words;
    return LayoutBuilder(
      builder: (_, box) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) => _x.value += d.delta.dx,
        onHorizontalDragEnd: (d) =>
            _releaseSide(d.primaryVelocity ?? 0, box.maxWidth),
        onHorizontalDragCancel: () => _to(_x, 0, 200),
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _x,
            builder: (_, child) => Opacity(
              opacity: (1 - _x.value.abs() / box.maxWidth).clamp(0.0, 1.0),
              child: Transform.translate(
                  offset: Offset(_x.value, 0), child: child),
            ),
            child: words,
          ),
        ),
      ),
    );
  }
}

class PlayPauseButton extends StatelessWidget {
  final double size;
  final bool filled;
  final double padding;
  const PlayPauseButton(
      {super.key, required this.size, this.filled = false, this.padding = 14});

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (_, __) {
        final fg = filled ? AppTheme.bg : AppTheme.textHigh;
        return IconButton(
          onPressed: c.toggle,
          tooltip: c.playing ? 'Pausa' : 'Riproduci',
          iconSize: size,
          style: filled
              ? IconButton.styleFrom(
                  backgroundColor: AppTheme.textHigh,
                  padding: EdgeInsets.all(padding))
              : null,
          icon: c.loading && c.playing
              ? SizedBox.square(
                  dimension: size,
                  child: Padding(
                    padding: EdgeInsets.all(size * .15),
                    child:
                        CircularProgressIndicator(strokeWidth: 2.5, color: fg),
                  ),
                )
              : PopIcon(
                  c.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: fg,
                  size: size),
        );
      },
    );
  }
}

/// A page with the mini player under it. The structure stays the same with
/// and without audio, so the page keeps its state when a song starts.
class WithMiniPlayer extends StatelessWidget {
  final Widget child;
  const WithMiniPlayer({super.key, required this.child});

  // On a computer the bar is the window's, not the page's.
  @override
  Widget build(BuildContext context) => AudioPageHost.of(context) != null
      ? child
      : ColoredBox(
          color: AppTheme.bg,
          child: Column(children: [
            Expanded(
              child: ListenableBuilder(
                listenable: AudioController.instance.nowPlaying,
                builder: (context, child) => MediaQuery.removePadding(
                  context: context,
                  removeBottom: AudioController.instance.active,
                  child: child!,
                ),
                child: child,
              ),
            ),
            const MiniPlayer(bottomInset: true),
          ]),
        );
}
