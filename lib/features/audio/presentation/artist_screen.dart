// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/grpc/grpc_errors.dart';
import '../../../core/theme/app_theme.dart';
import '../../media/data/media_repository.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
import 'audio_widgets.dart';
import 'cover_art.dart';
import 'mini_player.dart';

/// An artist: the picture, the songs listened to most, then the sections the
/// plugin gives (`extra.section`): albums, singles, similar artists…
class ArtistScreen extends StatefulWidget {
  final String pluginId;
  final String artistId;
  final String name;
  final String picture;
  const ArtistScreen(
      {super.key,
      required this.pluginId,
      required this.artistId,
      required this.name,
      this.picture = ''});

  @override
  State<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends State<ArtistScreen> {
  List<CatalogItem>? _items;
  CatalogItem? _about;
  String? _error;
  bool _allSongs = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadAbout();
  }

  Future<void> _load() async {
    try {
      final r = await getIt<MediaRepository>()
          .browse(widget.pluginId, widget.artistId, '', cache: true);
      if (mounted) setState(() => _items = r.items);
    } catch (e) {
      if (mounted) setState(() => _error = grpcMessage(e));
    }
  }

  Future<void> _loadAbout() async {
    try {
      final d = await getIt<MediaRepository>()
          .getDetails(widget.pluginId, widget.artistId);
      if (mounted) setState(() => _about = d.item);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final about = _about;
    final name =
        about != null && about.title.isNotEmpty ? about.title : widget.name;
    final picture = about != null && about.posterUrl.isNotEmpty
        ? about.posterUrl
        : widget.picture;
    final listeners = about?.extra['listeners'] ?? '';
    final bio = about?.extra['plot'] ?? '';
    // One id however the page was reached, so "Segui" agrees with itself.
    final id = about?.extra['artist_id'] ?? '';
    final self = CatalogItem(
        id: id.isNotEmpty ? id : widget.artistId,
        title: name,
        posterUrl: picture,
        mediaType: 'music',
        isDir: true,
        extra: {'kind': 'artist'}.entries);
    final items = _items ?? const <CatalogItem>[];
    final songs = tracksOf(widget.pluginId, items);
    final sections = <String, List<CatalogItem>>{};
    for (final i in items) {
      if (i.isDir) (sections[i.extra['section'] ?? 'Altro'] ??= []).add(i);
    }
    final shown = _allSongs ? songs : songs.take(5).toList();
    final width = MediaQuery.sizeOf(context).width;
    final height = (width * .92).clamp(260.0, 420.0);
    Widget box(Widget w) => SliverToBoxAdapter(child: w);
    return WithMiniPlayer(
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        body: CustomScrollView(slivers: [
          SliverAppBar(
            pinned: true,
            stretch: true,
            expandedHeight: height,
            backgroundColor: AppTheme.bg,
            surfaceTintColor: Colors.transparent,
            foregroundColor: AppTheme.textHigh,
            flexibleSpace: FlexibleSpaceBar(
              titlePadding: const EdgeInsetsDirectional.fromSTEB(56, 0, 16, 14),
              title: Text(name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 22,
                      height: 1.1,
                      fontWeight: FontWeight.w800)),
              background: Stack(fit: StackFit.expand, children: [
                FittedBox(
                    fit: BoxFit.cover,
                    child: FullCover(picture, size: width, radius: 0)),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0, .5, 1],
                      colors: [Colors.black38, Colors.black12, AppTheme.bg],
                    ),
                  ),
                ),
              ]),
            ),
          ),
          box(Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 12, 0),
            child: Row(children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (listeners.isNotEmpty)
                        Text(listeners,
                            style: const TextStyle(
                                color: AppTheme.textMid, fontSize: 13)),
                      const SizedBox(height: 6),
                      SaveButton(
                          pluginId: widget.pluginId, item: self, follow: true),
                    ]),
              ),
              ShuffleButton(tracks: songs, source: self),
              const SizedBox(width: 6),
              BigPlayButton(tracks: songs, source: self),
            ]),
          )),
          if (_error != null)
            box(AudioMessage(_error!, onRetry: () {
              setState(() => _error = null);
              _load();
              _loadAbout();
            }))
          else if (_items == null)
            box(const AudioLoading())
          else if (items.isEmpty)
            box(const AudioMessage('Nessun contenuto'))
          else ...[
            if (songs.isNotEmpty) ...[
              box(const AudioSection(
                  title: 'Popolari', child: SizedBox.shrink())),
              TrackSliver(
                tracks: shown,
                numbered: true,
                onTap: (_, i) =>
                    playAudio(context, songs, index: i, source: self),
              ),
              if (songs.length > 5)
                box(Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                    child: TextButton(
                      onPressed: () => setState(() => _allSongs = !_allSongs),
                      style: TextButton.styleFrom(
                          foregroundColor: AppTheme.textMid),
                      child: Text(_allSongs ? 'Mostra meno' : 'Mostra altro'),
                    ),
                  ),
                )),
            ],
            for (final s in sections.entries)
              box(AudioSection(
                title: s.key,
                onAll: s.value.length < 4
                    ? null
                    : () => pushAudioPage(
                        context,
                        AudioAllScreen(
                            pluginId: widget.pluginId,
                            title: s.key,
                            items: s.value)),
                child: AudioCards(pluginId: widget.pluginId, items: s.value),
              )),
          ],
          if (bio.isNotEmpty)
            box(AudioSection(
              title: 'Informazioni',
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(bio,
                    style: const TextStyle(
                        color: AppTheme.textMid, fontSize: 14, height: 1.5)),
              ),
            )),
          box(const SizedBox(height: 28)),
        ]),
      ),
    );
  }
}
