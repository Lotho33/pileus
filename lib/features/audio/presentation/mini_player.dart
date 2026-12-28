// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/motion.dart';
import '../../../core/theme/app_theme.dart';
import '../audio_controller.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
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
  // How far the card is pulled down, and its words sideways.
  late final _y = AnimationController.unbounded(vsync: this, value: 0);
  late final _x = AnimationController.unbounded(vsync: this, value: 0);

  @override
  void dispose() {
    _y.dispose();
    _x.dispose();
    super.dispose();
  }

  Future<void> _to(AnimationController a, double v, int ms) async {
    if (a.value == v) return;
    if (!uiAnimations || MediaQuery.disableAnimationsOf(context)) {
      a.value = v;
      return;
    }
    await a.animateTo(v,
        duration: Duration(milliseconds: ms), curve: Curves.easeOutCubic);
  }

  Future<void> _releaseDown(double velocity) async {
    if (velocity < -200 || _y.value < -24) {
      _y.value = 0;
      openNowPlaying(context);
    } else if (velocity > 350 || _y.value > 36) {
      await _to(_y, 110, 130);
      _c.stop();
      if (mounted) _y.value = 0;
    } else {
      _to(_y, 0, 180);
    }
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
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _c,
        builder: (context, _) {
          final t = _c.track;
          return ColoredBox(
            color: widget.bottomInset ? AppTheme.bg : AppTheme.surface,
            child: AnimatedSize(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : motionDuration(const Duration(milliseconds: 220)),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: t == null
                  ? const SizedBox(width: double.infinity)
                  : _bar(context, t),
            ),
          );
        },
      );

  Widget _bar(BuildContext context, AudioTrack t) {
    final bar = GestureDetector(
      onVerticalDragUpdate: (d) => _y.value += d.delta.dy,
      onVerticalDragEnd: (d) => _releaseDown(d.primaryVelocity ?? 0),
      onVerticalDragCancel: () => _to(_y, 0, 180),
      child: AnimatedBuilder(
        animation: _y,
        builder: (_, child) => Transform.translate(
            offset: Offset(0, _y.value < 0 ? 0 : _y.value), child: child),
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
                return LinearProgressIndicator(
                  value: total > 0
                      ? (_c.position.inMilliseconds / total).clamp(0.0, 1.0)
                      : 0,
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
  const PlayPauseButton({super.key, required this.size, this.filled = false});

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
                  padding: const EdgeInsets.all(14))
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

  @override
  Widget build(BuildContext context) => ColoredBox(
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
