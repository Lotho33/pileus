// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import '../../../media/my_list.dart';
import '../../audio_controller.dart';
import '../../audio_history.dart';
import '../../audio_track.dart';
import '../audio_actions.dart'
    show albumOf, artistItem, countSongs, showItem, toggleFavourite;
import '../track_tile.dart' show AudioCover;
import 'tv_audio_pages.dart' show openTvAudio;

/// What can be done with a song or an episode, from the right of the screen:
/// → on its row, or "Altro" in the player. [remove]: it is in the queue.
Future<void> showTvTrackMenu(BuildContext context, AudioTrack t,
    {VoidCallback? remove}) {
  final c = AudioController.instance;
  final messenger = ScaffoldMessenger.maybeOf(context);
  void say(String text) => messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)));
  final here = c.track?.id == t.id;
  final saved = MyList.instance.contains(t.pluginId, t.id);
  final heard =
      t.isPodcast && (AudioHistory.positions(t.pluginId)[t.id]?.done ?? false);
  final actions = <(IconData, String, VoidCallback)>[
    if (c.active && !here && remove == null) ...[
      (
        Icons.playlist_add_rounded,
        'Aggiungi alla coda',
        () {
          final added = c.addToQueue([t]);
          final n = c.queue.queued.length;
          say(added != null && added.isEmpty
              ? 'È già in coda'
              : n < 2 || t.isPodcast
                  ? 'Aggiunto alla coda'
                  : 'Aggiunto alla coda: ${countSongs(n)}');
        }
      ),
      (
        Icons.playlist_play_rounded,
        'Ascolta subito dopo',
        () {
          c.playNext(t);
          say('Parte dopo quello in ascolto');
        }
      ),
    ],
    if (remove != null)
      (Icons.playlist_remove_rounded, 'Togli dalla coda', remove),
    if (MyList.instance.supported)
      (
        saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        saved
            ? 'Togli dai preferiti'
            : t.isPodcast
                ? 'Salva l\'episodio'
                : 'Aggiungi ai preferiti',
        () {
          if (messenger != null) {
            toggleFavourite(messenger, t.pluginId, t.toItem());
          }
        }
      ),
    if (t.isPodcast)
      (
        heard
            ? Icons.radio_button_unchecked_rounded
            : Icons.check_circle_outline_rounded,
        heard ? 'Segna come da ascoltare' : 'Segna come ascoltato',
        () => c.markListened(t, !heard)
      ),
    if (!t.isPodcast && t.radioId.isNotEmpty)
      (
        Icons.sensors_rounded,
        'Continua con brani simili',
        () async {
          final name = 'Radio di ${t.title}';
          if (!here) {
            c.play([t], context: name);
            return;
          }
          say(await c.radioFromCurrent(name)
              ? 'Dopo questo, brani simili'
              : 'Brani simili non disponibili ora');
        }
      ),
    if (t.artistId.isNotEmpty)
      (
        Icons.person_outline_rounded,
        'Vai all\'artista',
        () => openTvAudio(context, t.pluginId, artistItem(t))
      ),
    if (!t.isPodcast && (t.albumId.isNotEmpty || t.radioId.isNotEmpty))
      (
        Icons.album_outlined,
        'Vai all\'album',
        () async {
          final album = await albumOf(t);
          if (album == null) {
            say('Album non disponibile per questo brano');
          } else if (context.mounted) {
            openTvAudio(context, t.pluginId, album);
          }
        }
      ),
    if (t.isPodcast && t.showId.isNotEmpty)
      (
        Icons.podcasts_rounded,
        'Vai al podcast',
        () => openTvAudio(context, t.pluginId, showItem(t))
      ),
  ];
  if (actions.isEmpty) return Future.value();
  final back = FocusManager.instance.primaryFocus;
  return showGeneralDialog<VoidCallback>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Chiudi',
    barrierColor: Colors.black54,
    transitionDuration: AppScale.motion(const Duration(milliseconds: 200)),
    transitionBuilder: (_, a, __, child) => SlideTransition(
        position: Tween(begin: const Offset(.12, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
        child: FadeTransition(opacity: a, child: child)),
    pageBuilder: (_, __, ___) => _Menu(track: t, actions: actions),
  ).then((run) {
    // Back on the row first: a page opened from here returns there.
    back?.requestFocus();
    run?.call();
  });
}

class _Menu extends StatelessWidget {
  final AudioTrack track;
  final List<(IconData, String, VoidCallback)> actions;
  const _Menu({required this.track, required this.actions});

  @override
  Widget build(BuildContext context) {
    double u(double px) => AppScale.space(context, px);
    void close([VoidCallback? run]) {
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).pop(run);
      }
    }

    return Align(
      alignment: Alignment.centerRight,
      child: Material(
        color: AppTheme.surface,
        child: SizedBox(
          width: u(600),
          height: double.infinity,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(u(28), u(64), u(40), u(40)),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: EdgeInsets.fromLTRB(u(14), 0, 0, u(26)),
                child: Row(children: [
                  AudioCover(track.cover,
                      size: u(96), radius: u(8), podcast: track.isPodcast),
                  SizedBox(width: u(20)),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(track.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: AppTheme.textHigh,
                                  fontSize: u(26),
                                  height: 1.2,
                                  fontWeight: FontWeight.w800)),
                          Text(track.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: AppTheme.textMid, fontSize: u(21))),
                        ]),
                  ),
                ]),
              ),
              for (final (i, (icon, label, run)) in actions.indexed)
                TvFocusable(
                  autofocus: i == 0,
                  onActivate: () => close(run),
                  onEsc: close,
                  onLeft: close,
                  onRight: () {},
                  builder: (_, focused) => Container(
                    width: double.infinity,
                    padding: EdgeInsets.symmetric(
                        horizontal: u(20), vertical: u(16)),
                    decoration: BoxDecoration(
                        color: focused ? AppTheme.textHigh : Colors.transparent,
                        borderRadius: BorderRadius.circular(u(10))),
                    child: Row(children: [
                      Icon(icon,
                          size: u(30),
                          color: focused ? AppTheme.bg : AppTheme.textMid),
                      SizedBox(width: u(20)),
                      Expanded(
                        child: Text(label,
                            style: TextStyle(
                                color:
                                    focused ? AppTheme.bg : AppTheme.textHigh,
                                fontSize: u(25),
                                fontWeight: FontWeight.w600)),
                      ),
                    ]),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
