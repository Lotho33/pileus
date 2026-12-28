import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/di/injection.dart';
import '../../../../core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/media_type.dart';
import '../../../media/bloc/continue_watching_bloc.dart';
import '../../../media/bloc/continue_watching_state.dart';
import '../../../media/bloc/discovery_bloc.dart';
import '../../../media/bloc/discovery_event.dart';
import '../../../media/bloc/discovery_state.dart';
import '../../../media/data/continue_watching_item.dart';
import '../../../media/my_list.dart';
import '../../../media/plugin_kinds.dart';
import '../../../media/presentation/widgets/plugin_nav.dart' show PluginIcon;
import '../../audio_controller.dart';
import '../../audio_history.dart';
import '../../audio_playlists.dart';
import '../../audio_track.dart';
import '../audio_actions.dart'
    show forgetPlayed, kLikedId, likedItem, ownPlaylistItem;
import '../audio_home.dart'
    show AudioMixes, followedShows, greetingAt, newEpisodesOf;
import 'tv_audio_pages.dart';
import 'tv_shelves.dart';
import 'tv_track_menu.dart';

/// The home of a music or podcast plugin on a TV: the same content as the
/// phone's (audio_home.dart), as rows.
class TvAudioHome extends StatefulWidget {
  final PluginInfo plugin;

  /// Where the home gives the focus back (the side menu closing).
  final FocusNode focusNode;
  final VoidCallback onOpenNav;
  final VoidCallback onSearch;
  const TvAudioHome(
      {super.key,
      required this.plugin,
      required this.focusNode,
      required this.onOpenNav,
      required this.onSearch});

  @override
  State<TvAudioHome> createState() => _TvAudioHomeState();
}

class _TvAudioHomeState extends State<TvAudioHome> {
  final _blocs = <String, DiscoveryBloc>{};
  final _subs = <StreamSubscription<Object?>>[];
  late final _changes = Listenable.merge([
    AudioController.instance.nowPlaying,
    AudioHistory.changes,
    AudioPlaylists.instance,
    MyList.instance,
  ]);
  List<AudioTrack> _new = const [];
  String _asked = '';

  String get _id => widget.plugin.pluginId;
  bool get _podcast => PluginKinds.of(widget.plugin) == MediaKind.podcast;

  @override
  void initState() {
    super.initState();
    _openCatalogs();
    MyList.instance.addListener(_loadNew);
    if (!_podcast) AudioPlaylists.instance.refresh();
    _loadNew();
  }

  @override
  void didUpdateWidget(TvAudioHome old) {
    super.didUpdateWidget(old);
    _openCatalogs();
  }

  void _openCatalogs() {
    for (final c in widget.plugin.catalogs) {
      if (_blocs.containsKey(c.id)) continue;
      // The first one may be on its way since the splash.
      final key = '$_id::${c.id}';
      final DiscoveryBloc b;
      if (getIt.isRegistered<DiscoveryBloc>(instanceName: key)) {
        b = getIt<DiscoveryBloc>(instanceName: key);
        getIt.unregister<DiscoveryBloc>(instanceName: key);
      } else {
        b = getIt<DiscoveryBloc>()..add(_ask(c));
      }
      _blocs[c.id] = b;
      _subs.add(b.stream.listen((_) {
        if (mounted) setState(() {});
      }));
    }
  }

  LoadCatalogEvent _ask(CatalogDef c, {bool again = false}) => LoadCatalogEvent(
      pluginId: _id,
      catalogId: c.id,
      cacheTtlSeconds: c.cacheTtlSeconds,
      forceRefresh: again);

  void _retry() {
    for (final c in widget.plugin.catalogs) {
      if (_blocs[c.id]?.state is! DiscoveryLoaded) {
        _blocs[c.id]?.add(_ask(c, again: true));
      }
    }
  }

  Future<void> _loadNew() async {
    if (!_podcast) return;
    final shows = followedShows(_id);
    final key = shows.map((s) => s.id).join('|');
    if (key == _asked) return;
    _asked = key;
    final found = await newEpisodesOf(_id, shows);
    if (mounted && key == _asked) setState(() => _new = found);
  }

  @override
  void dispose() {
    MyList.instance.removeListener(_loadNew);
    for (final s in _subs) {
      s.cancel();
    }
    for (final b in _blocs.values) {
      b.close();
    }
    super.dispose();
  }

  void _open(CatalogItem item, List<CatalogItem> among) =>
      openTvAudio(context, _id, item, among: among);

  TvShelf _shelf(String id, String title, List<CatalogItem> items,
          {Map<String, double> progress = const {},
          bool? kinds,
          void Function(CatalogItem)? forget}) =>
      TvShelf(
          id: id,
          title: title,
          items: items,
          progress: progress,
          kinds: kinds,
          menuOf: (i) => tvItemMenu(context, _id, i,
              forget: forget == null ? null : () => forget(i)),
          onOpen: _open);

  List<TvShelf> _music() {
    final lists = AudioHistory.recentLists(_id)
        .where((i) => i.id != kLikedId)
        .take(5)
        .toList();
    final saved = MyList.instance.forPlugin(_id).map(MyList.toCatalogItem);
    return [
      _shelf(
          'recent',
          'Ascoltati di recente',
          [
            if (MyList.instance.supported) likedItem(),
            ...lists,
            for (final t in AudioHistory.recent(_id).take(12)) t.toItem(),
          ],
          kinds: true,
          forget: (i) => forgetPlayed(_id, i)),
      _shelf('own', 'Le tue playlist', [
        for (final p in AudioPlaylists.instance.all(_id)) ownPlaylistItem(p)
      ]),
      _shelf('mixes', 'Fatti per te', AudioMixes.of(_id)),
      _shelf('artists', 'I tuoi artisti', [
        for (final i in saved)
          if (isArtistItem(i)) i
      ]),
      _shelf('albums', 'Album e playlist salvati', [
        for (final i in saved)
          if (i.isDir && !isArtistItem(i)) i
      ]),
    ];
  }

  List<TvShelf> _podcasts(ContinueWatchingState s) {
    final left = s is ContinueWatchingLoaded
        ? s.items.where((i) => i.providerID == _id).toList()
        : const <ContinueWatchingItem>[];
    final heard = AudioHistory.positions(_id);
    return [
      TvShelf(
        id: 'continue',
        title: 'Continua ad ascoltare',
        items: [for (final i in left) AudioTrack.fromContinue(i).toItem()],
        progress: {for (final i in left) i.playableID: i.progressFraction},
        menuOf: (i) => tvItemMenu(context, _id, i),
        onOpen: (item, _) {
          final i = left.firstWhere((i) => i.playableID == item.id);
          playTvAudio(context, [AudioTrack.fromContinue(i)],
              from: Duration(seconds: i.progressTime.round()));
        },
      ),
      _shelf('new', 'Nuovi episodi', [
        for (final t in _new)
          if (!(heard[t.id]?.done ?? false)) t.toItem()
      ], progress: {
        for (final t in _new)
          if (heard[t.id] case final p?) t.id: p.fraction
      }),
      _shelf('shows', 'I tuoi podcast', followedShows(_id)),
    ];
  }

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<ContinueWatchingBloc, ContinueWatchingState>(
        builder: (context, cw) => ListenableBuilder(
          listenable: _changes,
          builder: (context, _) => _page(context, cw),
        ),
      );

  Widget _page(BuildContext context, ContinueWatchingState cw) {
    double u(double px) => AppScale.space(context, px);
    var failed = false, pending = false;
    final shelves = [
      ...(_podcast ? _podcasts(cw) : _music()).where((s) => s.items.isNotEmpty),
    ];
    for (final c in widget.plugin.catalogs) {
      final s = _blocs[c.id]!.state;
      if (s is DiscoveryLoaded) {
        if (s.items.isNotEmpty) shelves.add(_shelf(c.id, c.name, s.items));
      } else if (s is DiscoveryError) {
        failed = true;
      } else {
        pending = true;
        shelves.add(TvShelf(
            id: c.id,
            title: c.name,
            items: const [],
            loading: true,
            onOpen: _open));
      }
    }
    final now = AudioController.instance.track;
    // Under the search bar, which every home has at its top.
    return ColoredBox(
      color: AppTheme.bg,
      child: Padding(
        padding: EdgeInsets.only(top: u(104)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: EdgeInsets.fromLTRB(u(56), 0, u(56), u(10)),
            child: Row(children: [
              PluginIcon(pluginId: _id, size: u(44), color: AppTheme.primary),
              SizedBox(width: u(18)),
              Text(greetingAt(DateTime.now()),
                  style: TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: u(42),
                      fontWeight: FontWeight.w800)),
              const Spacer(),
              if (now != null) TvNowPlayingLabel(now),
            ]),
          ),
          Expanded(
            child: shelves.isEmpty && !pending
                ? _Nothing(
                    failed: failed,
                    name: widget.plugin.name,
                    focusNode: widget.focusNode,
                    onRetry: _retry,
                    onOpenNav: widget.onOpenNav,
                    onSearch: widget.onSearch)
                : TvShelves(
                    shelves: shelves,
                    entry: widget.focusNode,
                    onTop: widget.onSearch,
                    onLeftEdge: widget.onOpenNav,
                  ),
          ),
        ]),
      ),
    );
  }
}

class _Nothing extends StatelessWidget {
  final bool failed;
  final String name;
  final FocusNode focusNode;
  final VoidCallback onRetry, onOpenNav, onSearch;
  const _Nothing(
      {required this.failed,
      required this.name,
      required this.focusNode,
      required this.onRetry,
      required this.onOpenNav,
      required this.onSearch});

  @override
  Widget build(BuildContext context) => TvMessage(
        failed
            ? 'Non è stato possibile caricare la home.'
            : 'Nessuna proposta da $name al momento. La ricerca funziona '
                'comunque.',
        focusNode: focusNode,
        onRetry: onRetry,
        onUp: onSearch,
        onLeft: onOpenNav,
      );
}
