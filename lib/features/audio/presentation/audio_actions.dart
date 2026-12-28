// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/theme/app_theme.dart';
import '../../../shared/utils/tap_guard.dart';
import '../../media/data/media_repository.dart';
import '../../media/my_list.dart';
import '../../player/resolve_and_play.dart' show PlayerLaunchGuard;
import '../../remote/remote_cast.dart';
import '../audio_controller.dart';
import '../audio_downloads.dart';
import '../audio_history.dart';
import '../audio_playlists.dart';
import '../audio_track.dart';
import '../list_pages.dart';
import 'artist_screen.dart';
import 'audio_collection_screen.dart';
import 'audio_motion.dart';
import 'audio_widgets.dart' show ListCover;
import 'episode.dart';
import 'now_playing_screen.dart';
import 'track_tile.dart';

/// "Brani che ti piacciono", as an entry among the lists played last.
const kLikedId = 'pileus-liked';

/// The songs and episodes on this device.
const kDownloadedId = 'pileus-downloaded';
CatalogItem downloadedItem(bool podcast) => CatalogItem(
    id: kDownloadedId,
    title: 'Scaricati',
    mediaType: podcast ? 'podcast' : 'music',
    isDir: true,
    extra: {'kind': 'downloaded', 'plot': 'Anche senza connessione'}.entries);

/// Asks for [tracks] and says so.
void downloadTracks(ScaffoldMessengerState messenger, List<AudioTrack> tracks) {
  if (tracks.isEmpty) return;
  final n = AudioDownloads.instance.request(tracks);
  _say(
      messenger,
      n == 0
          ? tracks.length == 1
              ? 'È già scaricato'
              : 'Sono già tutti scaricati'
          : n == 1
              ? 'Download avviato'
              : 'Download di $n ${tracks.first.isPodcast ? 'episodi' : 'brani'} avviato');
}

/// Off the device, with a way back.
void removeDownload(ScaffoldMessengerState messenger, AudioTrack t) {
  AudioDownloads.instance.remove(t);
  _say(messenger, 'Download rimosso',
      undo: () => AudioDownloads.instance.request([t]));
}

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

/// Where a song or an episode leads.
CatalogItem artistItem(AudioTrack t) => CatalogItem(
    id: t.artistId,
    title: t.subtitle,
    mediaType: 'music',
    isDir: true,
    extra: {'kind': 'artist'}.entries);

CatalogItem albumItem(AudioTrack t) => CatalogItem(
    id: t.albumId,
    title: t.album,
    posterUrl: t.cover,
    mediaType: 'music',
    isDir: true,
    extra: {'kind': 'album', 'plot': t.subtitle}.entries);

CatalogItem showItem(AudioTrack t) => CatalogItem(
    id: t.showId,
    title: t.subtitle,
    mediaType: 'podcast',
    posterUrl: t.cover,
    isDir: true);

/// The album of [t]. A search result doesn't say it, its radio (which starts
/// from the song itself) does. null: it has none, or it can't be known now.
Future<CatalogItem?> albumOf(AudioTrack t) async {
  if (t.albumId.isNotEmpty) return albumItem(t);
  if (t.isPodcast || t.radioId.isEmpty) return null;
  try {
    final r = await getIt<MediaRepository>()
        .browse(t.pluginId, t.radioId, '', cache: true);
    final same = tracksOf(t.pluginId, r.items)
        .where((x) => x.id == t.id && x.albumId.isNotEmpty)
        .firstOrNull;
    return same == null ? null : albumItem(same);
  } catch (_) {
    return null;
  }
}

/// Tap on a song's title.
Future<void> openAlbumOf(BuildContext context, AudioTrack t) async {
  final messenger = ScaffoldMessenger.of(context);
  final album = await albumOf(t);
  if (album == null) {
    _say(messenger, 'Album non disponibile per questo brano');
  } else if (context.mounted) {
    openAudioItem(context, t.pluginId, album);
  }
}

List<AudioTrack> likedSongs(String pluginId) => [
      for (final i in MyList.instance.forPlugin(pluginId))
        if (i.mediaType == 'music')
          if (MyList.toCatalogItem(i) case final c when !c.isDir)
            AudioTrack.fromItem(pluginId, c)
    ];

/// The songs or episodes of any list, without opening its page. Not [whole]:
/// the first page will do (a podcast's latest episode).
Future<List<AudioTrack>> tracksIn(String pluginId, CatalogItem item,
    {bool whole = true}) async {
  if (item.id == kLikedId) return likedSongs(pluginId);
  if (item.id == kDownloadedId) {
    return AudioDownloads.instance.tracksOf(pluginId);
  }
  if (item.id.startsWith(kPlaylistPrefix)) {
    final id = item.id.substring(kPlaylistPrefix.length);
    await AudioPlaylists.instance.open(id);
    return AudioPlaylists.instance.find(id)?.tracks ?? const [];
  }
  final pages = ListPages(pluginId, item.id);
  await pages.first();
  if (whole) await pages.all();
  return tracksOf(pluginId, pages.items, show: item);
}

/// Queues [tracks] and says so, with a way back.
void queueTracks(ScaffoldMessengerState messenger, List<AudioTrack> tracks) {
  if (tracks.isEmpty) return;
  final c = AudioController.instance;
  final added = c.addToQueue(tracks);
  if (added == null) return; // nothing was playing: it plays now
  if (added.isEmpty) {
    _say(messenger,
        tracks.length == 1 ? 'È già in coda' : 'Sono già tutti in coda');
    return;
  }
  _say(
      messenger,
      added.length == 1
          ? 'Aggiunto alla coda'
          : '${countSongs(added.length)} aggiunti alla coda',
      undo: () => c.removeAllFromQueue(added));
}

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
      index: index,
      shuffle: shuffle,
      from: from,
      context: source?.title ?? '',
      source: source);
}

/// Tap on a song, album, playlist, artist, podcast or episode. [among]: the
/// list it sits in, which becomes the queue.
void openAudioItem(BuildContext context, String pluginId, CatalogItem item,
    {List<CatalogItem> among = const []}) {
  if (item.isDir) {
    pushAudioPage(context, audioPageOf(pluginId, item));
    return;
  }
  final track = AudioTrack.fromItem(pluginId, item);
  if (track.isPodcast) {
    pushAudioPage(context, EpisodeScreen(track));
    return;
  }
  if (!TapGuard.acquire()) return;
  final list = tracksOf(pluginId, among);
  final at = list.indexWhere((t) => t.id == item.id);
  if (at < 0) {
    playAudio(context, [track]);
  } else {
    playAudio(context, list, index: at);
  }
}

Widget audioPageOf(String pluginId, CatalogItem item) {
  if (item.id == kLikedId) return AudioCollectionScreen.liked(pluginId);
  if (item.id == kDownloadedId) {
    return AudioCollectionScreen.downloaded(pluginId);
  }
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

/// "Rimuovi dagli ascoltati di recente": a song or a list, only from there.
void forgetPlayed(String pluginId, CatalogItem i) => i.isDir
    ? AudioHistory.forgetList(pluginId, i.id)
    : AudioHistory.forgetRecent(AudioTrack.fromItem(pluginId, i));

/// Long press or ⋮ on an album, artist, playlist or podcast.
Future<void> showListSheet(
    BuildContext context, String pluginId, CatalogItem item,
    {VoidCallback? forget}) async {
  if (!TapGuard.acquire()) return;
  final messenger = ScaffoldMessenger.of(context);
  final podcast = item.mediaType == 'podcast';
  final downloaded = item.id == kDownloadedId;
  final own =
      downloaded || item.id == kLikedId || item.id.startsWith(kPlaylistPrefix);
  final follow = podcast || isArtistItem(item);
  Future<void> load(void Function(List<AudioTrack>) then,
      {bool whole = true}) async {
    try {
      final tracks = await tracksIn(pluginId, item, whole: whole);
      if (tracks.isEmpty) {
        _say(messenger, podcast ? 'Nessun episodio' : 'Nessun brano');
      } else {
        then(tracks);
      }
    } catch (_) {
      _say(messenger, 'Non è stato possibile caricare «${item.title}»');
    }
  }

  void play(List<AudioTrack> tracks, {bool shuffle = false}) {
    if (!context.mounted) return;
    playAudio(context, podcast ? [tracks.first] : tracks,
        index:
            shuffle ? DateTime.now().microsecondsSinceEpoch % tracks.length : 0,
        shuffle: shuffle,
        source: item);
  }

  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppTheme.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      Widget action(IconData icon, String label, VoidCallback run) => ListTile(
            leading: Icon(icon, color: AppTheme.textMid),
            title:
                Text(label, style: const TextStyle(color: AppTheme.textHigh)),
            onTap: () {
              if (popIfCurrent(sheet)) run();
            },
          );
      final saved = MyList.instance.contains(pluginId, item.id);
      final plot = item.extra['plot'] ?? '';
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(children: [
                ListCover(item, size: 52, radius: 5),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: AppTheme.textHigh,
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700)),
                        if (plot.isNotEmpty)
                          Text(plot,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: AppTheme.textMid, fontSize: 13)),
                      ]),
                ),
              ]),
            ),
            const Divider(height: 1, color: AppTheme.border),
            action(
                Icons.play_arrow_rounded,
                podcast ? 'Riproduci l\'ultimo episodio' : 'Riproduci',
                () => load(play, whole: !podcast)),
            if (!podcast) ...[
              action(Icons.shuffle_rounded, 'Riproduzione casuale',
                  () => load((t) => play(t, shuffle: true))),
              if (!isArtistItem(item))
                action(Icons.playlist_add_rounded, 'Aggiungi alla coda',
                    () => load((t) => queueTracks(messenger, t))),
              if (!isArtistItem(item) &&
                  !downloaded &&
                  AudioDownloads.instance.supported(pluginId))
                action(Icons.download_rounded, 'Scarica',
                    () => load((t) => downloadTracks(messenger, t))),
            ],
            if (!own && MyList.instance.supported)
              action(
                  saved
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  follow
                      ? saved
                          ? 'Smetti di seguire'
                          : 'Segui'
                      : saved
                          ? 'Togli dalla libreria'
                          : 'Aggiungi alla libreria',
                  () => toggleFavourite(messenger, pluginId, item)),
            if (forget != null)
              action(Icons.close_rounded, 'Rimuovi dagli ascoltati di recente',
                  forget),
            const SizedBox(height: 8),
          ]),
        ),
      );
    },
  );
}

/// Opened from the full player, the page takes its place: the mini player is
/// the way back, as everywhere.
void pushAudioPage(BuildContext context, Widget page) {
  if (!TapGuard.acquire()) return;
  final route = MaterialPageRoute<void>(builder: (_) => page);
  final here = ModalRoute.of(context);
  here is NowPlayingRoute && here.isCurrent
      ? Navigator.of(context).pushReplacement(route)
      : Navigator.of(context).push(route);
}

void openNowPlaying(BuildContext context) {
  if (!TapGuard.acquire()) return;
  Navigator.of(context).push(NowPlayingRoute(const NowPlayingScreen()));
}

void _say(ScaffoldMessengerState m, String text, {VoidCallback? undo}) => m
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(
      content: Text(text),
      action: undo == null
          ? null
          : SnackBarAction(label: 'Annulla', onPressed: undo),
      // An action would keep it there until tapped.
      persist: false,
      duration: Duration(seconds: undo == null ? 2 : 3),
      behavior: SnackBarBehavior.floating));

/// Long press / ⋮ on a track. [remove]: "Togli da questa playlist".
Future<void> showTrackSheet(BuildContext context, AudioTrack t,
    {VoidCallback? remove, VoidCallback? forget}) async {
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
      final down = AudioDownloads.instance.stateOf(t);
      final heard = t.isPodcast &&
          (AudioHistory.positions(t.pluginId)[t.id]?.done ?? false);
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
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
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
              if (!t.isPodcast && AudioPlaylists.instance.supported)
                action(Icons.playlist_add_rounded, 'Aggiungi a una playlist',
                    () {
                  if (context.mounted) addToPlaylistSheet(context, t);
                }),
              if (down != AudioDownloadState.none ||
                  AudioDownloads.instance.supported(t.pluginId))
                switch (down) {
                  AudioDownloadState.none ||
                  AudioDownloadState.failed =>
                    action(Icons.download_rounded, 'Scarica',
                        () => downloadTracks(messenger, [t]),
                        about: down == AudioDownloadState.failed
                            ? (AudioDownloads.instance.errorOf(t).isEmpty
                                ? 'L\'ultima volta non è riuscito'
                                : AudioDownloads.instance.errorOf(t))
                            : 'Per ascoltarlo anche senza connessione'),
                  AudioDownloadState.waiting => action(
                      Icons.close_rounded,
                      'Annulla il download',
                      () => removeDownload(messenger, t)),
                  AudioDownloadState.ready => action(
                      Icons.download_done_rounded,
                      'Rimuovi il download',
                      () => removeDownload(messenger, t)),
                },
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
                  queueTracks(messenger, [t]);
                }, about: 'Dopo gli altri che hai messo in coda'),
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
                        ? 'Il brano non si interrompe'
                        : 'Parte da questo brano'),
              if (t.artistId.isNotEmpty)
                action(Icons.person_outline_rounded, 'Vai all\'artista',
                    () => open(audioPageOf(t.pluginId, artistItem(t)))),
              if (!t.isPodcast &&
                  (t.albumId.isNotEmpty || t.radioId.isNotEmpty))
                action(Icons.album_outlined, 'Vai all\'album', () {
                  if (context.mounted) openAlbumOf(context, t);
                }),
              if (t.isPodcast) ...[
                action(Icons.notes_rounded, 'Vai all\'episodio',
                    () => open(EpisodeScreen(t))),
                action(
                    heard
                        ? Icons.radio_button_unchecked_rounded
                        : Icons.check_circle_outline_rounded,
                    heard ? 'Segna come da ascoltare' : 'Segna come ascoltato',
                    () => c.markListened(t, !heard)),
              ],
              if (t.isPodcast && t.showId.isNotEmpty)
                action(Icons.podcasts_rounded, 'Vai al podcast',
                    () => open(audioPageOf(t.pluginId, showItem(t)))),
              if (t.shareUrl.isNotEmpty)
                action(Icons.link_rounded, 'Copia link', () async {
                  await Clipboard.setData(ClipboardData(text: t.shareUrl));
                  _say(messenger, 'Link copiato');
                }, about: 'Per mandarlo a qualcuno'),
              if (forget != null)
                action(Icons.close_rounded,
                    'Rimuovi dagli ascoltati di recente', forget),
              const SizedBox(height: 8),
            ]),
          ),
        ),
      );
    },
  );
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
