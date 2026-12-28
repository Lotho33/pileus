import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import '../../../media/my_list.dart';
import '../../audio_controller.dart';
import '../../audio_history.dart';
import '../../audio_track.dart';
import '../audio_actions.dart'
    show albumOf, artistItem, countSongs, kLikedId, showItem, toggleFavourite;
import '../audio_widgets.dart' show ListCover;
import '../track_tile.dart' show AudioCover;
import 'tv_audio_pages.dart' show openTvAudio;

/// What can be done with a song or an episode, from the right of the screen:
/// → on its row, or "Altro" in the player. [remove]: it is in the queue;
/// [forget]: it is among the ones played last.
Future<void> showTvTrackMenu(BuildContext context, AudioTrack t,
    {VoidCallback? remove, VoidCallback? forget}) {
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
    if (forget != null) _forget(forget),
  ];
  return _show(context, actions,
      cover: AudioCover(t.cover,
          size: AppScale.space(context, 96),
          radius: AppScale.space(context, 8),
          podcast: t.isPodcast),
      title: t.title,
      subtitle: t.subtitle);
}

typedef _Action = (IconData, String, VoidCallback);

_Action _forget(VoidCallback run) =>
    (Icons.close_rounded, 'Rimuovi dagli ascoltati di recente', run);

/// What opens the menu of a cover of the home, null where there is nothing to
/// do with it. [forget]: takes it out of the ones played last.
VoidCallback? tvItemMenu(
    BuildContext context, String pluginId, CatalogItem item,
    {VoidCallback? forget}) {
  if (item.id == kLikedId) return null;
  final t = item.isDir ? null : AudioTrack.fromItem(pluginId, item);
  if (t != null) {
    final any = forget != null ||
        MyList.instance.supported ||
        t.isPodcast ||
        t.radioId.isNotEmpty ||
        t.albumId.isNotEmpty ||
        t.artistId.isNotEmpty ||
        AudioController.instance.active &&
            AudioController.instance.track?.id != t.id;
    return any ? () => showTvTrackMenu(context, t, forget: forget) : null;
  }
  final follow = item.mediaType == 'podcast' || isArtistItem(item);
  final saved = MyList.instance.contains(pluginId, item.id);
  final actions = <_Action>[
    if (MyList.instance.supported &&
        !item.id.startsWith(kPlaylistPrefix) &&
        audioKindOf(item) != 'genre')
      (
        saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        follow
            ? saved
                ? 'Smetti di seguire'
                : 'Segui'
            : saved
                ? 'Togli dalla libreria'
                : 'Aggiungi alla libreria',
        () {
          final m = ScaffoldMessenger.maybeOf(context);
          if (m != null) toggleFavourite(m, pluginId, item);
        }
      ),
    if (forget != null) _forget(forget),
  ];
  if (actions.isEmpty) return null;
  return () => _show(context, actions,
      cover: ListCover(item,
          size: AppScale.space(context, 96),
          radius: AppScale.space(context, 8)),
      title: item.title,
      subtitle: item.extra['plot'] ?? '');
}

Future<void> _show(BuildContext context, List<_Action> actions,
    {required Widget cover, required String title, required String subtitle}) {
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
    pageBuilder: (_, __, ___) =>
        _Menu(cover: cover, title: title, subtitle: subtitle, actions: actions),
  ).then((run) {
    // Back on the row first: a page opened from here returns there.
    back?.requestFocus();
    run?.call();
  });
}

class _Menu extends StatefulWidget {
  final Widget cover;
  final String title, subtitle;
  final List<_Action> actions;
  const _Menu(
      {required this.cover,
      required this.title,
      required this.subtitle,
      required this.actions});

  @override
  State<_Menu> createState() => _MenuState();
}

class _MenuState extends State<_Menu> {
  // Opened with OK still down: some boxes go on reporting it as one press
  // after the other, and the first row must not take them for its own.
  static const _cascade = Duration(milliseconds: 220);
  late Timer _quiet = Timer(_cascade, () {});
  bool _stray = true;

  bool _onKey(KeyEvent e) {
    if (e.logicalKey == LogicalKeyboardKey.select ||
        e.logicalKey == LogicalKeyboardKey.enter) {
      if (e is KeyDownEvent && !_quiet.isActive) _stray = false;
      _quiet.cancel();
      _quiet = Timer(_cascade, () {});
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _quiet; // from the moment it opens
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    _quiet.cancel();
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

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
                  widget.cover,
                  SizedBox(width: u(20)),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(widget.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: AppTheme.textHigh,
                                  fontSize: u(26),
                                  height: 1.2,
                                  fontWeight: FontWeight.w800)),
                          Text(widget.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: AppTheme.textMid, fontSize: u(21))),
                        ]),
                  ),
                ]),
              ),
              for (final (i, (icon, label, run)) in widget.actions.indexed)
                TvFocusable(
                  autofocus: i == 0,
                  onActivate: () {
                    if (!_stray) close(run);
                  },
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
