// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/theme/app_theme.dart';
import '../../../shared/utils/tap_guard.dart';
import '../../media/my_list.dart';
import '../../player/resolve_and_play.dart' show PlayerLaunchGuard;
import '../../remote/remote_cast.dart';
import '../audio_controller.dart';
import '../audio_downloads.dart';
import '../audio_history.dart';
import '../audio_playlists.dart';
import '../audio_track.dart';
import 'artist_screen.dart';
import 'audio_collection_screen.dart';
import 'now_playing_screen.dart';
import 'track_tile.dart';

/// "Brani che ti piacciono", as an entry among the lists played last.
const kLikedId = 'pileus-liked';
CatalogItem likedItem() => CatalogItem(
    id: kLikedId,
    title: 'Brani che ti piacciono',
    mediaType: 'music',
    isDir: true,
    extra: {'kind': 'liked'}.entries);

CatalogItem ownPlaylistItem(AudioPlaylist p) => CatalogItem(
    id: '$kPlaylistPrefix${p.id}',
    title: p.name,
    posterUrl: p.cover,
    mediaType: 'music',
    isDir: true,
    extra: {'kind': 'own_playlist', 'plot': countSongs(p.count)}.entries);

String countSongs(int n) => n == 1 ? '1 brano' : '$n brani';

/// Plays [tracks] from [index] here, or the one at [index] on the TV chosen
/// with "Guarda su TV" (which has no audio queue: it opens its own player).
/// [source]: the album, playlist or artist they come from.
void playAudio(BuildContext context, List<AudioTrack> tracks,
    {int index = 0,
    bool shuffle = false,
    Duration? from,
    CatalogItem? source}) {
  if (tracks.isEmpty) return;
  final t = tracks[index];
  if (RemoteCast.instance.target.value != null) {
    PlayerLaunchGuard.push(
      GoRouter.of(context),
      '/player/${t.pluginId}/${Uri.encodeComponent(t.id)}',
      extra: {
        'title': t.title,
        'mediaType': t.mediaType,
        'poster': t.cover,
        if (t.isPodcast) 'showTitle': t.subtitle else 'artist': t.subtitle,
        if (t.showId.isNotEmpty) 'parentId': t.showId,
        if (from != null) 'seekTo': from.inSeconds,
      },
    );
    return;
  }
  if (source != null && !t.isPodcast) {
    AudioHistory.addRecentList(t.pluginId, source);
  }
  AudioController.instance.play(tracks,
      index: index, shuffle: shuffle, from: from, context: source?.title ?? '');
}

/// Tap on a song, album, playlist, artist, podcast or episode. [among]: the
/// list it sits in, which becomes the queue.
void openAudioItem(BuildContext context, String pluginId, CatalogItem item,
    {List<CatalogItem> among = const []}) {
  if (item.isDir) {
    pushAudioPage(context, audioPageOf(pluginId, item));
    return;
  }
  if (!TapGuard.acquire()) return;
  final list = tracksOf(pluginId, among);
  final at = list.indexWhere((t) => t.id == item.id);
  // Episodes play one at a time: what follows in a podcast's list is the
  // *previous* episode. "Aggiungi alla coda" builds a longer one.
  if (at < 0 || list[at].isPodcast) {
    playAudio(context, [AudioTrack.fromItem(pluginId, item)]);
  } else {
    playAudio(context, list, index: at);
  }
}

Widget audioPageOf(String pluginId, CatalogItem item) {
  if (item.id == kLikedId) return AudioCollectionScreen.liked(pluginId);
  if (item.id.startsWith(kPlaylistPrefix)) {
    return AudioCollectionScreen.own(
        pluginId, item.id.substring(kPlaylistPrefix.length));
  }
  return isArtistItem(item)
      ? ArtistScreen(
          pluginId: pluginId,
          artistId: item.id,
          name: item.title,
          picture: item.posterUrl)
      : AudioCollectionScreen(pluginId: pluginId, item: item);
}

/// Long press on an album, artist, playlist or podcast.
void showListSheet(BuildContext context, String pluginId, CatalogItem item) {
  if (item.id == kLikedId || item.id.startsWith(kPlaylistPrefix)) return;
  toggleFavourite(ScaffoldMessenger.of(context), pluginId, item);
}

void pushAudioPage(BuildContext context, Widget page) {
  if (!TapGuard.acquire()) return;
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
}

void openNowPlaying(BuildContext context) {
  if (!TapGuard.acquire()) return;
  Navigator.of(context).push(PageRouteBuilder<void>(
    fullscreenDialog: true,
    transitionDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 280),
    pageBuilder: (_, __, ___) => const NowPlayingScreen(),
    // Up from the mini player, and back down into it.
    transitionsBuilder: (_, a, __, child) => SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero)
          .animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ));
}

void _say(ScaffoldMessengerState m, String text) => m
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(
      content: Text(text),
      duration: const Duration(seconds: 2),
      behavior: SnackBarBehavior.floating));

/// The server's own words when a track could not be downloaded ("Solo in
/// streaming", a refused CreateDownload, a copy that broke), so the sheet and
/// the SnackBar show the reason instead of a generic error.
String _downloadError(Object e) =>
    e is AudioDownloadException ? e.reason : '$e';

Future<void> _startDownload(ScaffoldMessengerState m, AudioTrack t) async {
  _say(m, 'Download avviato');
  try {
    // Completes when the file is on the phone.
    await AudioDownloads.instance.download(t);
    if (AudioDownloads.instance.state(t).isDownloaded) {
      _say(m, 'Scaricato: ${t.title}');
    }
  } catch (e) {
    _say(m, _downloadError(e));
  }
}

Future<void> _dropDownload(ScaffoldMessengerState m, AudioTrack t) async {
  await AudioDownloads.instance.remove(t);
  _say(m, 'Download tolto dal telefono');
}

/// Long press / ⋮ on a track. [remove]: "Togli da questa playlist".
Future<void> showTrackSheet(BuildContext context, AudioTrack t,
    {VoidCallback? remove}) async {
  if (!TapGuard.acquire()) return;
  final messenger = ScaffoldMessenger.of(context);
  final c = AudioController.instance;
  void open(Widget page) {
    if (context.mounted) pushAudioPage(context, page);
  }

  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppTheme.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      Widget action(IconData icon, String label, VoidCallback run,
              {String? about}) =>
          ListTile(
            leading: Icon(icon, color: AppTheme.textMid),
            title:
                Text(label, style: const TextStyle(color: AppTheme.textHigh)),
            subtitle: about == null
                ? null
                : Text(about,
                    style: const TextStyle(
                        color: AppTheme.textLow, fontSize: 12.5)),
            onTap: () {
              if (popIfCurrent(sheet)) run();
            },
          );
      final saved = MyList.instance.contains(t.pluginId, t.id);
      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.75),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TrackTile(track: t),
              if (t.notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(t.notes,
                      style: const TextStyle(
                          color: AppTheme.textMid, fontSize: 13, height: 1.4)),
                ),
              const Divider(height: 1, color: AppTheme.border),
              if (MyList.instance.supported)
                action(
                    saved
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    saved
                        ? 'Togli dai brani che ti piacciono'
                        : t.isPodcast
                            ? 'Salva l\'episodio'
                            : 'Aggiungi ai brani che ti piacciono',
                    () => toggleFavourite(messenger, t.pluginId, t.toItem())),
              // Offline: only where this device can keep files (and only on
              // the phone's sheet — the TV/desktop UIs offer nothing here).
              if (AudioDownloads.instance.offersDownload)
                ListenableBuilder(
                  listenable: AudioDownloads.instance,
                  builder: (_, __) => _DownloadRow(track: t),
                ),
              if (!t.isPodcast && AudioPlaylists.instance.supported)
                action(Icons.playlist_add_rounded, 'Aggiungi a una playlist',
                    () {
                  if (context.mounted) addToPlaylistSheet(context, t);
                }),
              if (remove != null)
                action(Icons.playlist_remove_rounded,
                    'Togli da questa playlist', remove),
              // Pointless on what is playing already.
              if (c.active && c.track!.id != t.id) ...[
                action(Icons.playlist_play_rounded, 'Ascolta subito dopo', () {
                  c.playNext(t);
                  _say(messenger, 'Parte dopo quello in ascolto');
                }, about: 'Parte appena finisce quello in ascolto'),
                action(Icons.queue_music_rounded, 'Aggiungi alla coda', () {
                  c.addToQueue(t);
                  _say(messenger, 'Aggiunto alla coda');
                }, about: 'In fondo, dopo tutto il resto'),
              ],
              if (!t.isPodcast && t.radioId.isNotEmpty)
                action(Icons.sensors_rounded, 'Continua con brani simili',
                    () async {
                  final name = 'Radio di ${t.title}';
                  if (c.track?.id != t.id) {
                    if (!context.mounted) return;
                    playAudio(context, [t],
                        source: CatalogItem(
                            id: t.radioId,
                            title: name,
                            posterUrl: t.cover,
                            mediaType: 'music',
                            isDir: true,
                            extra: {'kind': 'playlist', 'plot': 'Brani simili'}
                                .entries));
                    return;
                  }
                  // Already playing: it isn't started over.
                  final ok = await c.radioFromCurrent(name);
                  _say(
                      messenger,
                      ok
                          ? 'Dopo questo, brani simili'
                          : 'Brani simili non disponibili ora');
                },
                    about: c.track?.id == t.id
                        ? 'Il brano non si interrompe; sostituiscono la coda'
                        : 'Parte da questo brano; sostituisce la coda'),
              if (t.artistId.isNotEmpty)
                action(
                    Icons.person_outline_rounded,
                    'Vai all\'artista',
                    () => open(ArtistScreen(
                        pluginId: t.pluginId,
                        artistId: t.artistId,
                        name: t.subtitle))),
              if (t.albumId.isNotEmpty)
                action(
                    Icons.album_outlined,
                    'Vai all\'album',
                    () => open(AudioCollectionScreen(
                        pluginId: t.pluginId,
                        item: CatalogItem(
                            id: t.albumId,
                            title: t.album,
                            posterUrl: t.cover,
                            mediaType: 'music',
                            isDir: true,
                            extra: {'kind': 'album', 'plot': t.subtitle}
                                .entries)))),
              if (t.isPodcast && t.showId.isNotEmpty)
                action(
                    Icons.podcasts_rounded,
                    'Vai al podcast',
                    () => open(AudioCollectionScreen(
                        pluginId: t.pluginId,
                        item: CatalogItem(
                            id: t.showId,
                            title: t.subtitle,
                            mediaType: 'podcast',
                            posterUrl: t.cover,
                            isDir: true)))),
              if (t.shareUrl.isNotEmpty)
                action(Icons.link_rounded, 'Copia link', () async {
                  await Clipboard.setData(ClipboardData(text: t.shareUrl));
                  _say(messenger, 'Link copiato');
                }, about: 'Per mandarlo a qualcuno'),
              const SizedBox(height: 8),
            ]),
          ),
        ),
      );
    },
  );
}

/// The sheet's offline entry for one track: "Scarica", how far the download
/// has got, or "Rimuovi download". The sheet stays open while it runs, so the
/// progress can be watched here; when the plugin or the server refuses, the
/// refusal is the row's own subtitle.
class _DownloadRow extends StatelessWidget {
  final AudioTrack track;

  const _DownloadRow({required this.track});

  @override
  Widget build(BuildContext context) {
    final d = AudioDownloads.instance;
    final s = d.state(track);
    final m = ScaffoldMessenger.of(context);
    Widget row(IconData icon, String title, String? about, VoidCallback? run) =>
        ListTile(
          leading: Icon(icon, color: AppTheme.textMid),
          title: Text(title, style: const TextStyle(color: AppTheme.textHigh)),
          subtitle: about == null
              ? null
              : Text(about,
                  style:
                      const TextStyle(color: AppTheme.textLow, fontSize: 12.5)),
          onTap: run,
        );
    switch (s.phase) {
      case AudioDownloadPhase.downloaded:
        return row(
            Icons.download_done_rounded,
            'Rimuovi download',
            'È su questo telefono, si ascolta senza rete',
            () => _dropDownload(m, track));
      case AudioDownloadPhase.failed:
        return row(
            Icons.download_rounded,
            'Riprova a scaricare',
            s.error.isEmpty ? 'Download non riuscito' : s.error,
            () => _startDownload(m, track));
      case AudioDownloadPhase.copying:
      case AudioDownloadPhase.onServer:
        final pct = (s.progress * 100).clamp(0, 100).round();
        return row(
            Icons.download_rounded,
            s.phase == AudioDownloadPhase.copying
                ? 'Copia sul telefono'
                : 'In preparazione sul server',
            pct > 0 ? '$pct%' : 'tra poco',
            null);
      case AudioDownloadPhase.absent:
        return row(Icons.download_rounded, 'Scarica',
            'Si ascolta anche senza rete', () => _startDownload(m, track));
    }
  }
}

/// The user's playlists, and a new one, to put [t] in.
Future<void> addToPlaylistSheet(BuildContext context, AudioTrack t) async {
  final messenger = ScaffoldMessenger.of(context);
  const failed = 'Non è stato possibile salvare la playlist';
  final playlists = AudioPlaylists.instance;
  playlists.refresh();
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppTheme.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * .7),
        child: ListenableBuilder(
            listenable: playlists,
            builder: (_, __) => ListView(shrinkWrap: true, children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text('Aggiungi a una playlist',
                        style: TextStyle(
                            color: AppTheme.textHigh,
                            fontSize: 17,
                            fontWeight: FontWeight.w700)),
                  ),
                  ListTile(
                    leading: const _PlusTile(),
                    title: const Text('Nuova playlist',
                        style: TextStyle(color: AppTheme.textHigh)),
                    onTap: () async {
                      if (!popIfCurrent(sheet) || !context.mounted) return;
                      final name = await askPlaylistName(context);
                      if (name == null) return;
                      final p = await playlists.create(t.pluginId, name, [t]);
                      _say(
                          messenger, p == null ? failed : 'Aggiunto a «$name»');
                    },
                  ),
                  for (final p in playlists.all(t.pluginId))
                    ListTile(
                      leading: AudioCover(p.cover, size: 48, radius: 4),
                      title: Text(p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: AppTheme.textHigh)),
                      subtitle: Text(countSongs(p.count),
                          style: const TextStyle(color: AppTheme.textLow)),
                      onTap: () async {
                        if (!popIfCurrent(sheet)) return;
                        final added = await playlists.add(p, t);
                        _say(
                            messenger,
                            switch (added) {
                              true => 'Aggiunto a «${p.name}»',
                              false => 'È già in «${p.name}»',
                              null => failed,
                            });
                      },
                    ),
                  const SizedBox(height: 8),
                ])),
      ),
    ),
  );
}

class _PlusTile extends StatelessWidget {
  const _PlusTile();
  @override
  Widget build(BuildContext context) => Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
            color: AppTheme.surface2, borderRadius: BorderRadius.circular(4)),
        child: const Icon(Icons.add_rounded, color: AppTheme.textHigh),
      );
}

/// null: cancelled.
Future<String?> askPlaylistName(BuildContext context, {String now = ''}) =>
    showDialog<String>(
        context: context, builder: (_) => _PlaylistNameDialog(now));

class _PlaylistNameDialog extends StatefulWidget {
  final String now;
  const _PlaylistNameDialog(this.now);
  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  late final _text = TextEditingController(text: widget.now);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final name = _text.text.trim();
    if (name.isNotEmpty) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(widget.now.isEmpty ? 'Nuova playlist' : 'Rinomina',
            style: const TextStyle(color: AppTheme.textHigh)),
        content: TextField(
          controller: _text,
          autofocus: true,
          maxLength: 60,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Nome'),
          onSubmitted: (_) => _done(),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Annulla')),
          FilledButton(onPressed: _done, child: const Text('Salva')),
        ],
      );
}

/// Favourites are "La mia lista" on the server, so they follow the profile.
Future<void> toggleFavourite(
    ScaffoldMessengerState messenger, String pluginId, CatalogItem item) async {
  final follow =
      isArtistItem(item) || item.isDir && item.mediaType == 'podcast';
  final added = await MyList.instance.toggle(MyList.itemFrom(pluginId, item));
  _say(
      messenger,
      switch (added) {
        true => follow
            ? 'Ora segui ${item.title}'
            : item.isDir
                ? 'Aggiunto alla libreria'
                : 'Aggiunto ai brani che ti piacciono',
        false => follow
            ? 'Non segui più ${item.title}'
            : item.isDir
                ? 'Tolto dalla libreria'
                : 'Tolto dai brani che ti piacciono',
        null => 'Non è stato possibile aggiornare la libreria',
      });
}
