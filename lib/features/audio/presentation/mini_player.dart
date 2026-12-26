// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../audio_controller.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
import 'cover_art.dart';
import 'now_playing_screen.dart' show FavouriteButton;
import 'track_tile.dart';

/// What is playing, a card over the bottom of every page: tap for the full
/// page, swipe sideways for another song, down to close. Takes no room when
/// nothing plays.
class MiniPlayer extends StatelessWidget {
  /// true when nothing sits below it (no navigation bar).
  final bool bottomInset;
  const MiniPlayer({super.key, this.bottomInset = false});

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final t = c.track;
        if (t == null) return const SizedBox.shrink();
        final bar = Dismissible(
          key: const ValueKey('mini-player'),
          direction: DismissDirection.down,
          onDismissed: (_) => c.stop(),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
            child: CoverTint(
                url: t.cover, builder: (_, tint) => _card(context, t, tint)),
          ),
        );
        return ColoredBox(
          color: bottomInset ? AppTheme.bg : AppTheme.surface,
          child: bottomInset ? SafeArea(top: false, child: bar) : bar,
        );
      },
    );
  }

  Widget _card(BuildContext context, AudioTrack t, Color tint) {
    final c = AudioController.instance;
    return Material(
      color: tint,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openNowPlaying(context),
        child: GestureDetector(
          onHorizontalDragEnd: t.isPodcast
              ? null
              : (d) {
                  final v = d.primaryVelocity ?? 0;
                  if (v < -250) c.next();
                  if (v > 250) c.previousTrack();
                },
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 7, 2, 6),
              child: Row(children: [
                AudioCover(t.cover, size: 42, radius: 5, podcast: t.isPodcast),
                const SizedBox(width: 11),
                Expanded(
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
                      Text(c.error ?? t.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: c.error == null
                                  ? Colors.white70
                                  : const Color(0xFFFFB4AB),
                              fontSize: 12)),
                    ],
                  ),
                ),
                if (t.isPodcast)
                  IconButton(
                    onPressed: () => c.seekBy(const Duration(seconds: 30)),
                    tooltip: 'Avanti di 30 secondi',
                    icon: const Icon(Icons.forward_30_rounded,
                        color: Colors.white),
                  )
                else
                  FavouriteButton(track: t, size: 23),
                const PlayPauseButton(size: 30),
                if (!t.isPodcast)
                  IconButton(
                    onPressed: c.canSkipNext ? c.next : null,
                    tooltip: 'Successivo',
                    disabledColor: Colors.white38,
                    color: Colors.white,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: StreamBuilder<Duration>(
                stream: c.positionStream,
                builder: (_, __) {
                  final total = c.duration.inMilliseconds;
                  return LinearProgressIndicator(
                    value: total > 0
                        ? (c.position.inMilliseconds / total).clamp(0.0, 1.0)
                        : 0,
                    minHeight: 2,
                    borderRadius: BorderRadius.circular(2),
                    backgroundColor: Colors.white24,
                    color: Colors.white,
                  );
                },
              ),
            ),
          ]),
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
              : Icon(c.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: fg),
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
              listenable: AudioController.instance,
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
