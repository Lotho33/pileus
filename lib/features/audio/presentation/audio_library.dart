// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/media_type.dart';
import '../../media/my_list.dart';
import '../audio_downloads.dart';
import '../audio_playlists.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
import 'audio_widgets.dart';
import 'mini_player.dart';
import 'track_tile.dart';

/// "La tua libreria" of one plugin: liked songs, own playlists, saved albums
/// and playlists, artists followed. For podcasts, the shows followed and the
/// episodes saved.
class AudioLibrary extends StatefulWidget {
  final String pluginId;
  final bool podcast;
  const AudioLibrary({super.key, required this.pluginId, this.podcast = false});

  @override
  State<AudioLibrary> createState() => _AudioLibraryState();
}

class _AudioLibraryState extends State<AudioLibrary> {
  String _kind = '';

  @override
  void initState() {
    super.initState();
    if (!widget.podcast) AudioPlaylists.instance.refresh();
  }

  static const _filters = [
    ('playlist', 'Playlist'),
    ('album', 'Album'),
    ('artist', 'Artisti'),
  ];

  static String _group(CatalogItem i) => switch (audioKindOf(i)) {
        'liked' || 'own_playlist' || 'playlist' => 'playlist',
        final k => k,
      };

  static String _caption(CatalogItem i) => switch (audioKindOf(i)) {
        'artist' => 'Artista',
        'own_playlist' => 'Playlist · ${i.extra['plot'] ?? ''}',
        'liked' => 'Playlist',
        _ => i.extra['plot'] ?? '',
      };

  Future<void> _new() async {
    final name = await askPlaylistName(context);
    if (name == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final p = await AudioPlaylists.instance.create(widget.pluginId, name);
    if (p == null) {
      messenger.showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Non è stato possibile salvare la playlist')));
    } else if (mounted) {
      openAudioItem(context, widget.pluginId, ownPlaylistItem(p));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([
          MyList.instance,
          AudioPlaylists.instance,
          AudioDownloads.instance
        ]),
        builder: (context, _) {
          final id = widget.pluginId;
          // What this device already has: songs and episodes that play with
          // no network at all, in the audio player (never the video one).
          final offline = AudioDownloads.instance.onDevice(pluginId: id);
          final saved = [
            for (final i in MyList.instance.forPlugin(id))
              if (isAudioMediaType(i.mediaType)) MyList.toCatalogItem(i)
          ];
          final all = widget.podcast
              ? saved
              : [
                  likedItem(),
                  for (final p in AudioPlaylists.instance.all(id))
                    ownPlaylistItem(p),
                  for (final i in saved)
                    if (i.isDir) i,
                ];
          final kinds = {for (final i in all) _group(i)};
          final filter = kinds.contains(_kind) ? _kind : '';
          final shown = [
            for (final i in all)
              if (filter.isEmpty || _group(i) == filter) i
          ];
          return CustomScrollView(slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                child: Row(children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: [
                        if (!widget.podcast)
                          for (final (kind, label) in _filters)
                            if (kinds.contains(kind))
                              AudioChip(
                                label: label,
                                on: filter == kind,
                                onTap: () => setState(
                                    () => _kind = filter == kind ? '' : kind),
                              ),
                      ]),
                    ),
                  ),
                  if (!widget.podcast && AudioPlaylists.instance.supported)
                    IconButton(
                      onPressed: _new,
                      tooltip: 'Nuova playlist',
                      icon: const Icon(Icons.add_rounded,
                          color: AppTheme.textHigh),
                    ),
                ]),
              ),
            ),
            if (shown.isEmpty)
              const SliverToBoxAdapter(
                  child: AudioMessage(
                      'I podcast che segui e gli episodi salvati appaiono qui.')),
            SliverList.builder(
              itemCount: shown.length,
              itemBuilder: (context, i) => AudioListRow(
                  pluginId: id, item: shown[i], caption: _caption(shown[i])),
            ),
            if (offline.isNotEmpty) ...[
              const SliverToBoxAdapter(child: _OfflineHeader()),
              SliverList.builder(
                itemCount: offline.length,
                itemBuilder: (context, i) => TrackTile(
                  track: offline[i],
                  onTap: () => playAudio(context, offline, index: i),
                  onMenu: () => showTrackSheet(context, offline[i]),
                ),
              ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ]);
        },
      );
}

/// The title of the "Scaricati" section: what is on this device and plays
/// with no network. Nothing here is a movie, so the rows are the audio ones
/// (square cover, audio player).
class _OfflineHeader extends StatelessWidget {
  const _OfflineHeader();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.fromLTRB(16, 24, 16, 6),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Scaricati',
                  style: TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 18,
                      height: 1.2,
                      fontWeight: FontWeight.w800)),
              SizedBox(height: 2),
              Text('Su questo telefono, si ascoltano anche senza rete',
                  style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
            ]),
      );
}

class AudioChip extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const AudioChip(
      {super.key, required this.label, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: on,
          showCheckmark: false,
          onSelected: (_) => onTap(),
          labelStyle: TextStyle(
              color: on ? AppTheme.bg : AppTheme.textHigh,
              fontSize: 13,
              fontWeight: FontWeight.w600),
          backgroundColor: AppTheme.surface2,
          selectedColor: AppTheme.textHigh,
          side: BorderSide.none,
          shape: const StadiumBorder(),
        ),
      );
}

/// A list (album, artist, show…) as a row.
class AudioListRow extends StatelessWidget {
  final String pluginId;
  final CatalogItem item;
  final String caption;
  const AudioListRow(
      {super.key,
      required this.pluginId,
      required this.item,
      required this.caption});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => openAudioItem(context, pluginId, item),
        onLongPress: () => item.isDir
            ? showListSheet(context, pluginId, item)
            : showTrackSheet(context, AudioTrack.fromItem(pluginId, item)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 7, 16, 7),
          child: Row(children: [
            ListCover(item, size: 58, radius: 5),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: AppTheme.textHigh,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600)),
                  if (caption.isNotEmpty)
                    Text(caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AppTheme.textMid, fontSize: 13)),
                ],
              ),
            ),
          ]),
        ),
      );
}

/// Search results: everything, or only songs, artists, albums, playlists.
/// A song plays alone (then its radio): the other results are versions of
/// the same one.
class AudioSearchResults extends StatefulWidget {
  final String pluginId;
  final List<CatalogItem> items;
  const AudioSearchResults(
      {super.key, required this.pluginId, required this.items});

  @override
  State<AudioSearchResults> createState() => _AudioSearchResultsState();
}

class _AudioSearchResultsState extends State<AudioSearchResults> {
  String _kind = '';
  static const _kinds = [
    ('song', 'Brani'),
    ('artist', 'Artisti'),
    ('album', 'Album'),
    ('playlist', 'Playlist'),
  ];

  @override
  Widget build(BuildContext context) {
    final has = {for (final i in widget.items) audioKindOf(i)};
    final kind = has.contains(_kind) ? _kind : '';
    final shown = [
      for (final i in widget.items)
        if (kind.isEmpty || audioKindOf(i) == kind) i
    ];
    return SliverMainAxisGroup(slivers: [
      if (has.length > 1)
        SliverToBoxAdapter(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
            child: Row(children: [
              for (final (k, label) in _kinds)
                if (has.contains(k))
                  AudioChip(
                      label: label,
                      on: kind == k,
                      onTap: () => setState(() => _kind = kind == k ? '' : k)),
            ]),
          ),
        ),
      SliverList.builder(
        itemCount: shown.length,
        itemBuilder: (context, i) {
          final item = shown[i];
          final t = AudioTrack.fromItem(widget.pluginId, item);
          final plot = item.extra['plot'] ?? '';
          return AudioListRow(
            pluginId: widget.pluginId,
            item: item,
            caption: item.isDir
                ? plot
                : [
                    if (audioKindOf(item) == 'song') 'Brano',
                    t.subtitle,
                    if (t.duration > Duration.zero) formatTrackTime(t.duration),
                  ].where((s) => s.isNotEmpty).join(' · '),
          );
        },
      ),
    ]);
  }
}

/// The library on a page of its own, opened from the home.
class LibraryScaffold extends StatelessWidget {
  final Widget child;
  const LibraryScaffold({super.key, required this.child});

  @override
  Widget build(BuildContext context) => WithMiniPlayer(
        child: Scaffold(
          backgroundColor: AppTheme.bg,
          appBar: AppBar(
            backgroundColor: AppTheme.bg,
            surfaceTintColor: Colors.transparent,
            foregroundColor: AppTheme.textHigh,
            title: const Text('La tua libreria',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          ),
          body: child,
        ),
      );
}
