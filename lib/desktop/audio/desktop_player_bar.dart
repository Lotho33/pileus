// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_theme.dart';
import '../../features/audio/audio_controller.dart';
import '../../features/audio/audio_queue.dart';
import '../../features/audio/audio_track.dart';
import '../../features/audio/presentation/audio_actions.dart';
import '../../features/audio/presentation/episode.dart';
import '../../features/audio/presentation/mini_player.dart'
    show PlayPauseButton;
import '../../features/audio/presentation/now_playing_screen.dart';
import '../../features/audio/presentation/track_tile.dart';
import '../../features/remote/remote_cast.dart';
import 'desktop_audio_frame.dart';

/// What is playing, along the bottom of the window: the song at the left, its
/// controls in the middle, favourite, lyrics, queue, timer, devices, volume and
/// the way out at the right.
class DesktopPlayerBar extends StatelessWidget {
  const DesktopPlayerBar({super.key});

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    return Material(
      color: AppTheme.surface2,
      shape: const Border(top: BorderSide(color: AppTheme.border)),
      child: RepaintBoundary(
        child: ListenableBuilder(
          listenable: Listenable.merge([c, DesktopAudioUi.instance]),
          builder: (context, _) {
            final t = c.track;
            if (t == null) return const SizedBox(height: 84);
            return SizedBox(
              height: 84,
              child: LayoutBuilder(builder: (context, box) {
                final roomy = box.maxWidth >= 1160;
                // At least what the tools take.
                final side =
                    (box.maxWidth * .29).clamp(roomy ? 404.0 : 268.0, 440.0);
                return Row(children: [
                  SizedBox(width: side, child: _Song(t)),
                  Expanded(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 620),
                        child: _Controls(t),
                      ),
                    ),
                  ),
                  SizedBox(width: side, child: _Tools(t, roomy: roomy)),
                ]);
              }),
            );
          },
        ),
      ),
    );
  }
}

Widget _button(IconData icon, String tip, VoidCallback? onTap,
        {bool on = false, double size = 21}) =>
    IconButton(
      onPressed: onTap,
      tooltip: tip,
      iconSize: size,
      visualDensity: VisualDensity.compact,
      color: on ? AppTheme.primary : AppTheme.textHigh,
      disabledColor: AppTheme.textLow,
      icon: Icon(icon),
    );

class _Song extends StatelessWidget {
  final AudioTrack t;
  const _Song(this.t);

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    final by = t.isPodcast ? t.showId : t.artistId;
    return Padding(
      padding: const EdgeInsets.only(left: 16),
      child: GestureDetector(
        onSecondaryTap: () => showTrackSheet(context, t),
        child: Row(children: [
          AudioCover(t.cover, size: 56, radius: 6, podcast: t.isPodcast),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Link(
                  t.title,
                  const TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 14,
                      fontWeight: FontWeight.w600),
                  () => t.isPodcast
                      ? pushAudioPage(context, EpisodeScreen(t))
                      : openAlbumOf(context, t),
                ),
                const SizedBox(height: 2),
                if (c.error case final error?)
                  _Link(
                    '$error · ${c.elsewhere ? 'Riproduci qui' : 'Riprova'}',
                    const TextStyle(color: Color(0xFFFFB4AB), fontSize: 12.5),
                    () => c.retry(takeOver: c.elsewhere),
                  )
                else
                  _Link(
                    t.subtitle,
                    const TextStyle(color: AppTheme.textMid, fontSize: 12.5),
                    by.isEmpty
                        ? null
                        : () => openAudioItem(context, t.pluginId,
                            t.isPodcast ? showItem(t) : artistItem(t)),
                  ),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

/// A line of text that leads somewhere; its whole text in the tooltip, it may
/// be cut.
class _Link extends StatelessWidget {
  final String text;
  final TextStyle style;
  final VoidCallback? onTap;
  const _Link(this.text, this.style, this.onTap);

  @override
  Widget build(BuildContext context) => Tooltip(
        message: text,
        waitDuration: const Duration(milliseconds: 700),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(4),
          child: Text(text,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        ),
      );
}

class _Controls extends StatelessWidget {
  final AudioTrack t;
  const _Controls(this.t);

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    final q = c.queue;
    const play = PlayPauseButton(size: 24, filled: true, padding: 8);
    return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: t.isPodcast
            ? [
                _button(Icons.skip_previous_rounded, 'Precedente', c.previous,
                    size: 26),
                _button(Icons.replay_rounded, 'Indietro di 15 secondi',
                    () => c.seekBy(const Duration(seconds: -15)),
                    size: 24),
                play,
                _button(Icons.forward_30_rounded, 'Avanti di 30 secondi',
                    () => c.seekBy(const Duration(seconds: 30)),
                    size: 24),
                _button(Icons.skip_next_rounded, 'Successivo',
                    c.canSkipNext ? c.next : null,
                    size: 26),
              ]
            : [
                _button(Icons.shuffle_rounded, 'Casuale', c.toggleShuffle,
                    on: q.shuffled),
                _button(Icons.skip_previous_rounded, 'Precedente', c.previous,
                    size: 26),
                play,
                _button(Icons.skip_next_rounded, 'Successivo',
                    c.canSkipNext ? c.next : null,
                    size: 26),
                _button(
                    q.repeat == AudioRepeat.one
                        ? Icons.repeat_one_rounded
                        : Icons.repeat_rounded,
                    switch (q.repeat) {
                      AudioRepeat.off => 'Ripeti: no',
                      AudioRepeat.all => 'Ripeti: tutto',
                      AudioRepeat.one => 'Ripeti: questo brano',
                    },
                    c.cycleRepeat,
                    on: q.repeat != AudioRepeat.off),
              ],
      ),
      SizedBox(
          height: 26,
          // It follows the seconds alone: a new length (the song just opened)
          // is told here, or the one before would stay until the next second.
          child: SeekRow(
              key: ValueKey((t.pluginId, t.id, c.duration)), inline: true)),
    ]);
  }
}

class _Tools extends StatelessWidget {
  final AudioTrack t;

  /// Room for the volume's slider and the timer too.
  final bool roomy;
  const _Tools(this.t, {required this.roomy});

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    final ui = DesktopAudioUi.instance;
    final narrow = DesktopAudioFrame.narrow(context);
    final open = ui.panel(narrow: narrow);
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        FavouriteButton(track: t, size: 21, compact: true),
        if (t.isPodcast)
          TextButton(
            onPressed: () => showSpeedSheet(context),
            style: TextButton.styleFrom(
                minimumSize: const Size(44, 36),
                padding: const EdgeInsets.symmetric(horizontal: 6)),
            child: Text(speedLabel(c.speed),
                style: TextStyle(
                    color: c.speed == 1 ? AppTheme.textHigh : AppTheme.primary,
                    fontWeight: FontWeight.w700)),
          )
        else
          _button(Icons.lyrics_outlined, 'Testo',
              () => ui.toggle(AudioPanel.lyrics, narrow: narrow),
              on: open == AudioPanel.lyrics),
        _button(Icons.queue_music_rounded, 'Coda',
            () => ui.toggle(AudioPanel.queue, narrow: narrow),
            on: open == AudioPanel.queue, size: 23),
        if (roomy)
          _button(Icons.bedtime_outlined, 'Timer di spegnimento',
              () => showSleepSheet(context),
              on: c.sleepAt != null || c.sleepAtEnd),
        ValueListenableBuilder(
          valueListenable: RemoteCast.instance.target,
          builder: (context, tv, _) => _button(
              tv == null ? Icons.tv_rounded : Icons.cast_connected_rounded,
              'Dispositivi',
              () => GoRouter.of(context).push('/remote'),
              on: tv != null),
        ),
        _Volume(slider: roomy),
        _button(Icons.close_rounded, 'Chiudi', ui.close),
      ]),
    );
  }
}

class _Volume extends StatefulWidget {
  final bool slider;
  const _Volume({required this.slider});

  @override
  State<_Volume> createState() => _VolumeState();
}

class _VolumeState extends State<_Volume> {
  final _c = AudioController.instance;
  // To come back to from silence.
  double _before = 1;

  @override
  Widget build(BuildContext context) {
    final v = _c.volume;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _button(
          v == 0
              ? Icons.volume_off_rounded
              : v < .5
                  ? Icons.volume_down_rounded
                  : Icons.volume_up_rounded,
          v == 0 ? 'Riattiva l\'audio' : 'Silenzia', () {
        if (v > 0) _before = v;
        _c.setVolume(v > 0 ? 0 : _before);
      }),
      if (widget.slider)
        SizedBox(
          width: 92,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              activeTrackColor: AppTheme.textHigh,
              inactiveTrackColor: AppTheme.textLow.withValues(alpha: .35),
              thumbColor: AppTheme.textHigh,
            ),
            child: Slider(
              value: v,
              semanticFormatterCallback: (v) => 'Volume ${(v * 100).round()}%',
              onChanged: (v) => _c.setVolume(v, save: false),
              onChangeEnd: _c.setVolume,
            ),
          ),
        ),
    ]);
  }
}
