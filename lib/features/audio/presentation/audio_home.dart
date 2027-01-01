// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/media_type.dart';
import '../../media/bloc/continue_watching_bloc.dart';
import '../../media/bloc/continue_watching_event.dart';
import '../../media/bloc/continue_watching_state.dart';
import '../../media/bloc/discovery_bloc.dart';
import '../../media/bloc/discovery_state.dart';
import '../../media/data/continue_watching_item.dart';
import '../../media/data/media_repository.dart';
import '../../media/my_list.dart';
import '../../media/plugin_kinds.dart';
import '../../media/presentation/widgets/plugin_nav.dart' show PluginIcon;
import '../audio_controller.dart';
import '../audio_history.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
import 'audio_host.dart';
import 'audio_library.dart';
import 'audio_widgets.dart';
import 'episode.dart';
import 'track_tile.dart';

/// "Buongiorno", "Buon pomeriggio", "Buonasera".
String greetingAt(DateTime t) => t.hour >= 5 && t.hour < 13
    ? 'Buongiorno'
    : t.hour >= 13 && t.hour < 18
        ? 'Buon pomeriggio'
        : 'Buonasera';

/// The home of a music or podcast plugin.
///  - music: what was played last, mixes from it, artists followed, then the
///    plugin's catalogs;
///  - podcasts: to finish, new episodes, followed, the plugin's catalogs.
class AudioHome extends StatelessWidget {
  final PluginInfo plugin;
  final Map<String, DiscoveryBloc> blocs;
  final Future<void> Function() onRefresh;
  const AudioHome(
      {super.key,
      required this.plugin,
      required this.blocs,
      required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final id = plugin.pluginId;
    final podcast = PluginKinds.of(plugin) == MediaKind.podcast;
    final wide = AudioPageHost.of(context) != null;
    void library() =>
        pushAudioPage(context, _LibraryPage(pluginId: id, podcast: podcast));
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        padding: wide
            ? const EdgeInsets.fromLTRB(16, 12, 16, 28)
            : const EdgeInsets.only(bottom: 28),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 8, 0),
            child: Row(children: [
              if (!wide) ...[
                PluginIcon(pluginId: id, size: 28, color: AppTheme.primary),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(greetingAt(DateTime.now()),
                    style: TextStyle(
                        color: AppTheme.textHigh,
                        fontSize: wide ? 32 : 24,
                        fontWeight: FontWeight.w800)),
              ),
              if (wide)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: OutlinedButton.icon(
                    onPressed: library,
                    icon: const Icon(Icons.library_music_outlined, size: 20),
                    label: const Text('La tua libreria'),
                    style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.textHigh,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 16)),
                  ),
                )
              else
                IconButton(
                  onPressed: library,
                  tooltip: 'La tua libreria',
                  icon: const Icon(Icons.library_music_outlined,
                      color: AppTheme.textHigh),
                ),
            ]),
          ),
          if (podcast) ...[
            _ContinueRow(id),
            _NewEpisodes(id),
            _Followed(id, title: 'I tuoi podcast', podcast: true),
          ] else ...[
            _RecentGrid(id),
            AudioMixes(id),
            _Followed(id, title: 'I tuoi artisti'),
          ],
          for (final c in plugin.catalogs)
            if (blocs[c.id] case final bloc?)
              BlocBuilder<DiscoveryBloc, DiscoveryState>(
                bloc: bloc,
                builder: (context, s) => _catalog(context, c, s, podcast),
              ),
          _Trouble(plugin: plugin, blocs: blocs, onRetry: onRefresh),
        ],
      ),
    );
  }

  Widget _catalog(
      BuildContext context, CatalogDef c, DiscoveryState s, bool podcast) {
    if (s is DiscoveryError) return const SizedBox.shrink(); // see _Trouble
    if (s is! DiscoveryLoaded) {
      return AudioSection(title: c.name, child: const _CardsSkeleton());
    }
    final items = s.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final songs = items.every((i) => !i.isDir) && !podcast;
    final genres = items.every((i) => audioKindOf(i) == 'genre');
    return AudioSection(
      title: c.name,
      onAll: items.length < 5 || genres
          ? null
          : () => pushAudioPage(
              context,
              AudioAllScreen(
                  pluginId: plugin.pluginId, title: c.name, items: items)),
      child: genres
          ? _Genres(pluginId: plugin.pluginId, items: items)
          : songs
              ? _SongPages(pluginId: plugin.pluginId, items: items)
              : AudioCards(pluginId: plugin.pluginId, items: items),
    );
  }
}

class _LibraryPage extends StatelessWidget {
  final String pluginId;
  final bool podcast;
  const _LibraryPage({required this.pluginId, required this.podcast});

  @override
  Widget build(BuildContext context) => LibraryScaffold(
      child: AudioLibrary(pluginId: pluginId, podcast: podcast));
}

/// Something to say, instead of rows that silently aren't there.
class _Trouble extends StatelessWidget {
  final PluginInfo plugin;
  final Map<String, DiscoveryBloc> blocs;
  final Future<void> Function() onRetry;
  const _Trouble(
      {required this.plugin, required this.blocs, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final rows = [
      for (final c in plugin.catalogs)
        if (blocs[c.id] case final b?) b
    ];
    if (rows.isEmpty) {
      return AudioMessage(
          'Nessuna proposta da ${plugin.name} al momento. La ricerca '
          'funziona comunque.',
          onRetry: onRetry);
    }
    return StreamBuilder<void>(
      stream: _merge(rows),
      builder: (context, _) {
        final failed = rows.where((b) => b.state is DiscoveryError).length;
        if (failed == 0) return const SizedBox.shrink();
        return AudioMessage(
            failed == rows.length
                ? 'Non è stato possibile caricare la home.'
                : 'Alcune sezioni non si sono caricate.',
            onRetry: onRetry);
      },
    );
  }

  static Stream<void> _merge(List<DiscoveryBloc> rows) => Stream.multi((out) {
        final subs = [
          for (final b in rows) b.stream.listen((_) => out.add(null))
        ];
        out.onCancel = () {
          for (final s in subs) {
            s.cancel();
          }
        };
      });
}

class _CardsSkeleton extends StatelessWidget {
  const _CardsSkeleton();

  @override
  Widget build(BuildContext context) => SizedBox(
        height: audioCardHeight(context),
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: AudioPageHost.of(context) == null ? 3 : 8,
          separatorBuilder: (_, __) => const SizedBox(width: 14),
          itemBuilder: (_, __) => Align(
            alignment: Alignment.topCenter,
            child: Container(
              width: audioCardSizeOf(context),
              height: audioCardSizeOf(context),
              decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(8)),
            ),
          ),
        ),
      );
}

/// A list of songs, four to a page, paged sideways: the whole list is the
/// queue of whichever is tapped.
class _SongPages extends StatefulWidget {
  final String pluginId;
  final List<CatalogItem> items;
  const _SongPages({required this.pluginId, required this.items});

  @override
  State<_SongPages> createState() => _SongPagesState();
}

class _SongPagesState extends State<_SongPages> {
  static const _perPage = 4;
  final _pages = PageController(viewportFraction: .92);

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tracks = tracksOf(widget.pluginId, widget.items);
    final rows = tracks.length < _perPage ? tracks.length : _perPage;
    final row = 30 + MediaQuery.textScalerOf(context).scale(1) * 36;
    if (AudioPageHost.of(context) != null) return _columns(context, tracks);
    return SizedBox(
      height: rows * (row < 64 ? 64 : row),
      child: PageView.builder(
        controller: _pages,
        padEnds: false,
        itemCount: (tracks.length / _perPage).ceil(),
        itemBuilder: (_, page) => Column(children: [
          for (var i = page * _perPage;
              i < tracks.length && i < (page + 1) * _perPage;
              i++)
            TrackTile(
              track: tracks[i],
              onTap: () => playAudio(context, tracks, index: i),
              onMenu: () => showTrackSheet(context, tracks[i]),
            ),
        ]),
      ),
    );
  }

  // On a computer: the first ones side by side, the rest in "Mostra tutto".
  Widget _columns(BuildContext context, List<AudioTrack> tracks) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: LayoutBuilder(builder: (context, box) {
          final columns = (box.maxWidth / 360).floor().clamp(1, 3);
          return Wrap(children: [
            for (var i = 0; i < tracks.length && i < columns * _perPage; i++)
              SizedBox(
                width: box.maxWidth / columns,
                child: TrackTile(
                  track: tracks[i],
                  onTap: () => playAudio(context, tracks, index: i),
                  onMenu: () => showTrackSheet(context, tracks[i]),
                ),
              ),
          ]);
        }),
      );
}

/// Genres and moods: coloured tiles in two rows, sideways.
class _Genres extends StatelessWidget {
  final String pluginId;
  final List<CatalogItem> items;
  const _Genres({required this.pluginId, required this.items});

  static Color colorOf(CatalogItem i) {
    final v = int.tryParse(i.extra['color'] ?? '', radix: 16);
    final hsl = HSLColor.fromColor(
        v == null ? AppTheme.primaryContainer : Color(0xFF000000 | v));
    // White text sits on it.
    return hsl.withLightness(hsl.lightness.clamp(.2, .42)).toColor();
  }

  @override
  Widget build(BuildContext context) {
    final height = 40 + MediaQuery.textScalerOf(context).scale(1) * 24;
    return SizedBox(
      height: height * 2 + 10,
      child: GridView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisExtent: 164,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10),
        itemCount: items.length,
        itemBuilder: (context, i) => Material(
          color: colorOf(items[i]),
          borderRadius: BorderRadius.circular(8),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => openAudioItem(context, pluginId, items[i]),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: Text(items[i].title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14.5,
                      height: 1.2,
                      fontWeight: FontWeight.w800)),
            ),
          ),
        ),
      ),
    );
  }
}

/// Liked songs, the lists and the songs played last: small tiles, two to a
/// row, as the first thing under the greeting.
class _RecentGrid extends StatelessWidget {
  final String pluginId;
  const _RecentGrid(this.pluginId);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([
          AudioController.instance.nowPlaying,
          AudioHistory.changes,
          MyList.instance,
        ]),
        builder: (context, _) {
          final lists = AudioHistory.recentLists(pluginId)
              .where((i) => i.id != kLikedId)
              .take(4)
              .toList();
          final tiles = <CatalogItem>[
            if (MyList.instance.supported) likedItem(),
            ...lists,
          ];
          for (final t in AudioHistory.recent(pluginId)) {
            if (tiles.length >= 8) break;
            tiles.add(t.toItem());
          }
          if (tiles.isEmpty) return const SizedBox.shrink();
          final wide = AudioPageHost.of(context) != null;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: wide ? 430 : 260,
                  mainAxisExtent: wide ? 64 : 56,
                  mainAxisSpacing: wide ? 12 : 8,
                  crossAxisSpacing: wide ? 12 : 8),
              children: [for (final t in tiles) _tile(context, t, wide)],
            ),
          );
        },
      );

  Widget _tile(BuildContext context, CatalogItem i, bool wide) {
    final now = AudioController.instance;
    final on = now.active &&
        (i.isDir ? now.context == i.title : now.track!.id == i.id);
    final what = audioCaption(i, kind: true);
    // Three lines in 56.
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.2);
    void menu() => i.isDir
        ? showListSheet(context, pluginId, i,
            forget: i.id == kLikedId ? null : () => forgetPlayed(pluginId, i))
        : showTrackSheet(context, AudioTrack.fromItem(pluginId, i),
            forget: () => forgetPlayed(pluginId, i));
    return Material(
      // A song played moves to the front: its cover moves with it, instead of
      // every tile loading another one.
      key: ValueKey(i.id),
      color: AppTheme.surface2,
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // A song alone, not as a list: it goes on with its radio or, without
        // one, with the other songs played last.
        onTap: () => openAudioItem(context, pluginId, i),
        onLongPress: menu,
        onSecondaryTap: wide ? menu : null,
        child: Row(children: [
          ListCover(i, size: wide ? 64 : 56, radius: 0),
          SizedBox(width: wide ? 14 : 9),
          Expanded(
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(i.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textScaler: scaler,
                      style: TextStyle(
                          color: on ? AppTheme.primary : AppTheme.textHigh,
                          fontSize: wide ? 14.5 : 12.5,
                          height: 1.2,
                          fontWeight: FontWeight.w700)),
                  // The same title can be there twice: the song, its album.
                  if (what.isNotEmpty)
                    Text(what,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textScaler: scaler,
                        style: const TextStyle(
                            color: AppTheme.textMid,
                            fontSize: 11,
                            height: 1.2)),
                ]),
          ),
          const SizedBox(width: 6),
        ]),
      ),
    );
  }
}

/// "Fatti per te": the radio of songs liked or played last, one per artist.
class AudioMixes extends StatelessWidget {
  final String pluginId;
  const AudioMixes(this.pluginId, {super.key});

  static List<CatalogItem> of(String pluginId) {
    final songs = [
      ...AudioHistory.recent(pluginId),
      for (final i in MyList.instance.forPlugin(pluginId))
        if (i.extra['is_dir'] != '1')
          AudioTrack.fromItem(pluginId, MyList.toCatalogItem(i)),
    ];
    final artists = <String>{};
    return [
      for (final t in songs)
        if (t.radioId.isNotEmpty &&
            t.subtitle.isNotEmpty &&
            artists.length < 10 &&
            artists.add(t.subtitle.split(RegExp(r', | e | & ')).first))
          CatalogItem(
              id: t.radioId,
              title: 'Mix di ${artists.last}',
              posterUrl: t.cover,
              mediaType: 'music',
              isDir: true,
              extra: {
                'kind': 'playlist',
                'plot': 'Da «${t.title}» e simili',
              }.entries)
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([AudioHistory.changes, MyList.instance]),
        builder: (context, _) {
          final mixes = of(pluginId);
          if (mixes.isEmpty) return const SizedBox.shrink();
          return AudioSection(
              title: 'Fatti per te',
              child: AudioCards(pluginId: pluginId, items: mixes));
        },
      );
}

/// Artists or podcasts followed.
class _Followed extends StatelessWidget {
  final String pluginId;
  final String title;
  final bool podcast;
  const _Followed(this.pluginId, {required this.title, this.podcast = false});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: MyList.instance,
        builder: (context, _) {
          final items = [
            for (final i in MyList.instance.forPlugin(pluginId))
              if (MyList.toCatalogItem(i) case final c
                  when podcast ? c.isDir : isArtistItem(c))
                c
          ];
          if (items.isEmpty) return const SizedBox.shrink();
          return AudioSection(
              title: title,
              child: AudioCards(pluginId: pluginId, items: items));
        },
      );
}

/// The podcasts followed whose new episodes are looked for.
List<CatalogItem> followedShows(String pluginId) => [
      for (final i in MyList.instance.forPlugin(pluginId))
        if (i.extra['is_dir'] == '1') MyList.toCatalogItem(i)
    ].take(10).toList();

/// The latest episode of each of [shows] out in the last two weeks.
Future<List<AudioTrack>> newEpisodesOf(
    String pluginId, List<CatalogItem> shows) async {
  final since = DateTime.now().subtract(const Duration(days: 14));
  final found = await Future.wait([
    for (final s in shows)
      getIt<MediaRepository>()
          .browse(pluginId, s.id, '', cache: true)
          .then((r) => tracksOf(pluginId, r.items, show: s)
              .take(3)
              .where(
                  (t) => DateTime.tryParse(t.airDate)?.isAfter(since) ?? false)
              .firstOrNull)
          .catchError((Object _) => null)
  ]);
  return found.nonNulls.toList()
    ..sort((a, b) => b.airDate.compareTo(a.airDate));
}

/// The latest episode of each followed show, if recent and not listened to.
class _NewEpisodes extends StatefulWidget {
  final String pluginId;
  const _NewEpisodes(this.pluginId);

  @override
  State<_NewEpisodes> createState() => _NewEpisodesState();
}

class _NewEpisodesState extends State<_NewEpisodes> {
  List<AudioTrack> _episodes = const [];
  String _asked = '';

  @override
  void initState() {
    super.initState();
    MyList.instance.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    MyList.instance.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final shows = followedShows(widget.pluginId);
    final key = shows.map((s) => s.id).join('|');
    if (key == _asked) return;
    _asked = key;
    final found = await newEpisodesOf(widget.pluginId, shows);
    if (!mounted || key != _asked) return;
    setState(() => _episodes = found);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: AudioHistory.changes, builder: (context, _) => _row(context));

  Widget _row(BuildContext context) {
    final heard = AudioHistory.positions(widget.pluginId);
    final list = [
      for (final t in _episodes)
        if (!(heard[t.id]?.done ?? false)) t
    ];
    if (list.isEmpty) return const SizedBox.shrink();
    return AudioSection(
      title: 'Nuovi episodi',
      child: Column(children: [
        for (final t in list.take(5))
          EpisodeTile(
              key: ValueKey(t.id),
              track: t,
              progress: heard[t.id],
              showCover: true),
      ]),
    );
  }
}

/// Episodes left halfway, on any device.
class _ContinueRow extends StatelessWidget {
  final String pluginId;
  const _ContinueRow(this.pluginId);

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<ContinueWatchingBloc, ContinueWatchingState>(
        builder: (context, s) {
          final items = s is ContinueWatchingLoaded
              ? s.items.where((i) => i.providerID == pluginId).toList()
              : const <ContinueWatchingItem>[];
          if (items.isEmpty) return const SizedBox.shrink();
          return AudioSection(
            title: 'Continua ad ascoltare',
            child: SizedBox(
              height: audioCardHeight(context) + 7,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: items.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) {
                  final t = AudioTrack.fromContinue(items[i]);
                  final size = audioCardSizeOf(context);
                  return AudioCard(
                    size: size,
                    cover: AudioCover(t.cover,
                        size: size, radius: 8, podcast: true),
                    title: t.title,
                    subtitle: t.subtitle,
                    progress: items[i].progressFraction,
                    onTap: () => playAudio(context, [t],
                        from: Duration(seconds: items[i].progressTime.round())),
                    onLongPress: () => _menu(context, items[i], t),
                  );
                },
              ),
            ),
          );
        },
      );

  void _menu(BuildContext context, ContinueWatchingItem i, AudioTrack t) {
    final bloc = context.read<ContinueWatchingBloc>();
    showAudioSheet(
      context,
      scrolls: false,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TrackTile(track: t),
          ListTile(
            leading: const Icon(Icons.check_circle_outline_rounded,
                color: AppTheme.textMid),
            title: const Text('Segna come ascoltato',
                style: TextStyle(color: AppTheme.textHigh)),
            onTap: () {
              Navigator.of(sheet).pop();
              AudioController.instance.markListened(t, true);
            },
          ),
          ListTile(
            leading:
                const Icon(Icons.more_horiz_rounded, color: AppTheme.textMid),
            title: const Text('Altre azioni',
                style: TextStyle(color: AppTheme.textHigh)),
            onTap: () {
              Navigator.of(sheet).pop();
              showTrackSheet(context, t);
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: Color(0xFFFF6B6B)),
            title: const Text('Rimuovi da Continua ad ascoltare',
                style: TextStyle(color: Color(0xFFFF6B6B))),
            onTap: () {
              Navigator.of(sheet).pop();
              bloc.add(RemoveContinueWatchingEvent(i.providerID, i.playableID));
            },
          ),
        ]),
      ),
    );
  }
}
