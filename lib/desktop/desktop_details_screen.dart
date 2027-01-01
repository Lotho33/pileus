import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../core/motion.dart';
import '../core/di/injection.dart';
import '../features/media/season_label.dart';
import '../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../core/grpc/grpc_errors.dart' show grpcMessage;
import '../core/theme/app_theme.dart';
import '../core/utils/image_sizing.dart';
import '../core/utils/media_type.dart';
import '../core/widgets/smart_logo.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_event.dart';
import '../features/downloads/bloc/download_options_cubit.dart'
    show DownloadTarget, DownloadBatchCandidate, DownloadBatchGroup;
import '../features/downloads/presentation/download_button.dart';
import '../features/media/bloc/details_bloc.dart';
import '../features/media/bloc/details_event.dart';
import '../features/media/bloc/details_state.dart';
import '../features/media/data/continue_watching_item.dart';
import '../features/media/data/media_repository.dart';
import '../features/player/continue_watching_launch.dart';
import '../features/player/episode_poster.dart';
import '../features/player/resolve_and_play.dart';
import '../features/player/resume_lookup.dart';
import '../features/player/source_continuity.dart' show defaultPlayStreamId;
import '../features/player/stream_warmer.dart';
import '../features/media/episode_kind.dart';
import '../shared/widgets/language_badge.dart';
import '../shared/widgets/language_chips.dart';
import '../shared/responsive.dart';
import '../shared/widgets/error_retry_view.dart';
import '../shared/widgets/meta_line.dart';
import 'widgets/bleed_backdrop.dart';
import '../shared/widgets/music_details_view.dart';
import 'widgets/desktop_card.dart';
import '../shared/widgets/my_list_button.dart';
import '../shared/widgets/trailer_button.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

/// Desktop-native details page: a wide backdrop header with the poster and
/// actions overlaid, then (for a series) season chips + an episode grid, and
/// related / similar rows.
class DesktopDetailsScreen extends StatelessWidget {
  final String pluginId;
  final String mediaId;
  final CatalogItem? preview;

  const DesktopDetailsScreen({
    super.key,
    required this.pluginId,
    required this.mediaId,
    this.preview,
  });

  void _back(BuildContext context) =>
      context.canPop() ? context.pop() : context.go('/home');

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => DetailsBloc(
        getIt<MediaRepository>(),
        refreshLogoMeta: true,
        onSessionExpired: () =>
            getIt<AuthBloc>().add(const SessionExpiredEvent()),
        onProfileLocked: dispatchProfileLocked,
      )..add(LoadDetailsEvent(pluginId: pluginId, mediaId: mediaId)),
      // Esc goes back on desktop — there's no platform back / didPopRoute
      // there, so without this the only way off this pushed route is the
      // small header back button. autofocus gives CallbackShortcuts a focus
      // node so Esc works before the user tabs into the content.
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              _back(context),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: AppTheme.bg,
            body: BlocBuilder<DetailsBloc, DetailsState>(
              builder: (context, s) {
                if (s is DetailsError) {
                  return _Error(
                    message: s.message,
                    onRetry: () => context.read<DetailsBloc>().add(
                        LoadDetailsEvent(pluginId: pluginId, mediaId: mediaId)),
                  );
                }
                final res = s is DetailsLoaded ? s.response : null;
                final item = res?.item ?? preview;
                if (item == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (mediaKindOf(item.mediaType) == MediaKind.music) {
                  return MusicDetailsView(
                      pluginId: pluginId, item: item, details: res);
                }
                return _Body(
                  pluginId: pluginId,
                  item: item,
                  details: res,
                  loading: s is DetailsLoading || s is DetailsInitial,
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  final String pluginId;
  final CatalogItem item;
  final DetailsResponse? details;
  final bool loading;

  const _Body({
    required this.pluginId,
    required this.item,
    required this.details,
    required this.loading,
  });

  bool get _isSeries =>
      item.mediaType == 'series' || (details?.hasSeries() ?? false);

  /// A plain folder: a plugin's `is_dir` node (a "Cartelle" catalog, a grouped
  /// season, a playlist). GetDetails answers it with the bare item, so the
  /// movie branch below would offer a Play on the folder id — never playable
  /// — and never show what is inside. The TV/mobile details screen falls back
  /// to directory browsing for the same shape (details_screen.dart); on
  /// desktop `/browse/<plugin>/<id>` lands here, so the children are rendered
  /// instead of the movie actions.
  bool get _isDirectory => item.isDir && !_isSeries;

  String get _plot {
    final d = details;
    if (d == null) return '';
    if (d.hasSeries()) return d.series.plot;
    if (d.hasMovie()) return d.movie.plot;
    if (d.hasEpisode()) return d.episode.plot;
    return '';
  }

  List<String> get _genres {
    final d = details;
    if (d == null) return const [];
    if (d.hasSeries()) return d.series.genres;
    if (d.hasMovie()) return d.movie.genres;
    return const [];
  }

  String get _logo {
    final d = details;
    if (d == null) return item.logoUrl;
    final l = d.hasSeries()
        ? d.series.logoUrl
        : d.hasMovie()
            ? d.movie.logoUrl
            : '';
    return l.isNotEmpty ? l : item.logoUrl;
  }

  LogoMeta? get _logoMeta {
    final d = details;
    final s = d != null && d.hasSeries() ? d.series : null;
    final m = d != null && d.hasMovie() ? d.movie : null;
    final url = s?.logoUrl ?? m?.logoUrl ?? '';
    final measured = s?.hasLogoMeta() ?? m?.hasLogoMeta() ?? false;
    // The same logo may already be measured on the catalog item.
    if (url.isEmpty || (!measured && url == item.logoUrl)) {
      return item.logoMeta;
    }
    return s?.logoMeta ?? m?.logoMeta;
  }

  String get _fanart {
    final d = details;
    final f = d == null
        ? ''
        : d.hasSeries()
            ? d.series.fanartUrl
            : d.hasMovie()
                ? d.movie.fanartUrl
                : '';
    return f.isNotEmpty ? f : item.bannerUrl;
  }

  List<SeasonInfo> get _seasons =>
      details?.hasSeries() == true ? details!.series.seasons : const [];

  Future<void> _play(BuildContext context, {String? sourceLabel}) async {
    if (_isSeries && _seasons.isNotEmpty) {
      final season = _seasons.firstWhere((s) => s.episodeCount > 0,
          orElse: () => _seasons.first);
      final messenger = ScaffoldMessenger.of(context);
      try {
        final browse = await getIt<MediaRepository>()
            .browse(pluginId, season.directoryId, '', cache: true);
        if (!context.mounted) return;
        // Episodes-first, items-as-fallback — a plugin that does not tag its
        // season's rows as episodes answers on `items` (the same rule as
        // episodesOf and mobile's _play): reading `episodes` alone dropped the
        // tap into the movie branch below, sending the series' own id to the
        // player («Nessuna sorgente disponibile») even though the episodes
        // exist.
        final eps = browse.episodes.isNotEmpty
            ? browse.episodes
            : [
                for (final i in browse.items)
                  if (!i.isDir)
                    EpisodeInfo(
                      id: i.id,
                      title: i.title,
                      episodeNumber: i.episodeNumber,
                      seasonNumber: i.seasonNumber,
                      thumbnailUrl: i.posterUrl,
                    )
              ];
        if (eps.isNotEmpty) {
          _playEpisode(context, season, eps, 0);
          return;
        }
      } catch (e) {
        // Used to be unguarded, and onPlay() drops this Future: a failing
        // Browse escaped as an uncaught async error and the button did
        // nothing at all, with no message — same guard as mobile's _play.
        messenger.showSnackBar(SnackBar(
          content: Text('Impossibile caricare gli episodi: ${grpcMessage(e)}'),
          behavior: SnackBarBehavior.floating,
        ));
        return;
      }
    }
    // Movie fallback — the CW poster must be the horizontal
    // extra['cover_url'] when the plugin has one, never the plain
    // backdrop/vertical poster. See posterForMovie().
    final movieFanart =
        details?.hasMovie() == true ? details!.movie.fanartUrl : '';
    await resolveAndPlay(
      context,
      pluginId,
      item.id,
      extra: {
        'title': item.title,
        'poster': posterForMovie(
          coverUrl: item.extra['cover_url'] ?? '',
          fanartUrl: movieFanart,
          posterUrl: item.posterUrl,
        ),
        'mediaType': item.mediaType,
        if (sourceLabel != null) 'sourceLabel': sourceLabel,
      },
    );
  }

  /// [chooseLanguage]: a tap on the episode itself — see resolveAndPlay.
  void _playEpisode(
      BuildContext context, SeasonInfo season, List<EpisodeInfo> eps, int i,
      {bool chooseLanguage = false}) {
    resolveAndPlay(
      context,
      pluginId,
      eps[i].id,
      chooseLanguage: chooseLanguage,
      episode: eps[i],
      extra: {
        'title': eps[i].title,
        'showTitle': item.title,
        'poster': eps[i].thumbnailUrl.isNotEmpty
            ? eps[i].thumbnailUrl
            : (item.extra['cover_url']?.isNotEmpty == true
                ? item.extra['cover_url']
                : item.posterUrl),
        'seriesPoster': item.posterUrl,
        'seriesCoverUrl': item.extra['cover_url'] ?? '',
        // The series' own stable id — never season.directoryId: writing the
        // season folder's id here would leave the Continue Watching row's
        // parentId pointing at a season, not the series; opening "Dettagli"
        // on that row then calls GetDetails on a plain season folder, which
        // has episodes but none of the series' own plot/genres/full season
        // list — the "metadata missing, only episodes shown" symptom. This
        // one method backs both the Play button and every direct
        // episode-tile tap (see _playEpisode's callers), so a single fix
        // covers both entry points.
        'parentId': item.id,
        'episodeList': eps.map((e) => e.id).toList(),
        'episodeTitles': eps.map((e) => e.title).toList(),
        'episodeThumbs': eps.map((e) => e.thumbnailUrl).toList(),
        'episodeNumbers': eps.map((e) => e.episodeNumber).toList(),
        'seasonNumbers': eps.map((e) => e.seasonNumber).toList(),
        'episodeIndex': i,
        // Without these, auto-advance/next-episode across a season boundary
        // silently no-ops — same fields mobile's equivalent call sites send.
        'allSeasonIds': _seasons.map((s) => s.directoryId).toList(),
        'allSeasonLabels': _seasons.map((s) => s.label).toList(),
        'seasonIndex': _seasons.indexOf(season),
        // Series-level metadata for the continue-watching card + its hero —
        // always the series' own plot, never the episode's (_plot already
        // prefers hasSeries() over hasEpisode()/hasMovie() above).
        'plot': _plot,
        'rating': item.rating,
        'year': (details?.hasSeries() == true && details!.series.year > 0)
            ? details!.series.year
            : item.year,
        'genres': _genres,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ResponsiveBuilder(
      builder: (context, bp, c) {
        final headerH = (c.maxHeight * 0.52).clamp(360.0, 620.0);
        final big = bp.atLeastLarge;
        // One left edge for the poster/metadata and the rows below it.
        final pad = bp.gutter;

        // One SliverList, not a sliver per part: the header's backdrop bleeds
        // under the rows below it (bleedArtHeight), and a viewport paints its
        // first sliver on top of the later ones, which hid the rows behind the
        // art. A SliverList paints its children in order, like the home.
        return CustomScrollView(
          slivers: [
            SliverList.list(children: [
              _Header(
                pluginId: pluginId,
                fanart: _fanart,
                logo: _logo,
                logoMeta: _logoMeta,
                item: item,
                seasons: _seasons,
                isSeries: _isSeries,
                isDirectory: _isDirectory,
                plot: _plot,
                genres: _genres,
                details: details,
                loading: loading,
                height: headerH,
                pad: pad,
                big: big,
                onPlay: (label) => _play(context, sourceLabel: label),
              ),
              Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: kMaxContentWidth),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(pad, 8, pad, 48),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_isDirectory)
                          _DesktopDirectoryGrid(pluginId: pluginId, item: item),
                        if (_isSeries && _seasons.isNotEmpty)
                          _DesktopSeasons(
                            seasons: _seasons,
                            pluginId: pluginId,
                            onPlay: (s, eps, i) => _playEpisode(
                                context, s, eps, i,
                                chooseLanguage: true),
                            seriesId: item.id,
                            seriesTitle: item.title,
                            seriesPosterFallback:
                                item.extra['cover_url']?.isNotEmpty == true
                                    ? item.extra['cover_url']!
                                    : item.posterUrl,
                          ),
                        _RelatedRows(pluginId: pluginId, details: details),
                      ],
                    ),
                  ),
                ),
              ),
            ]),
          ],
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  final String pluginId;
  final String fanart;
  final String logo;
  final LogoMeta? logoMeta;
  final CatalogItem item;
  final List<SeasonInfo> seasons;
  final bool isSeries;

  /// A plain folder: no action of its own, its grid below is the only one.
  final bool isDirectory;
  final String plot;
  final List<String> genres;
  final DetailsResponse? details;
  final bool loading;
  final double height;
  final double pad;
  final bool big;
  // [sourceLabel]: a language picked on the movie's chips, null = the rule's.
  final void Function(String? sourceLabel) onPlay;

  const _Header({
    required this.pluginId,
    required this.fanart,
    required this.logo,
    this.logoMeta,
    required this.item,
    required this.seasons,
    required this.isSeries,
    required this.isDirectory,
    required this.plot,
    required this.genres,
    this.details,
    required this.loading,
    required this.height,
    required this.pad,
    required this.big,
    required this.onPlay,
  });

  Widget _poster(BuildContext context, double w) {
    final h = w * 3 / 2;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: w,
        height: h,
        child: item.posterUrl.isNotEmpty
            ? CachedNetworkImage(
                // Web-only, no-op on every other platform — see image_sizing.dart's
                // "ImageRenderMethodForWeb.HttpGet" section for why every
                // CachedNetworkImage call site in the app sets this.
                imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
                imageUrl: posterSrc(item.posterUrl, cacheWidthFor(context, w)),
                memCacheWidth: cacheWidthFor(context, w),
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) =>
                    const ColoredBox(color: AppTheme.surface2),
              )
            : const ColoredBox(color: AppTheme.surface2),
      ),
    );
  }

  Widget _infoCol(BuildContext context) {
    final meta = <String>[
      if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
      if (item.year > 0) '${item.year}',
      if (isSeries && seasons.isNotEmpty)
        '${seasons.length} stagion${seasons.length == 1 ? 'e' : 'i'}',
    ].join('   ·   ');

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (logo.isNotEmpty)
            SmartLogo(
              url: logo,
              meta: logoMeta,
              maxWidth: big ? 460 : 360,
              maxHeight: big ? 130 : 100,
              fallback: _Title(item.title, big: big),
            )
          else
            _Title(item.title, big: big),
          if (meta.isNotEmpty) ...[
            SizedBox(height: big ? 14 : 10),
            MetaLine(meta,
                style: TextStyle(
                    color: AppTheme.textMid,
                    fontSize: big ? 15 : 13,
                    fontWeight: FontWeight.w600)),
          ],
          if (genres.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final g in genres.take(4))
                  Chip(
                    label: Text(g, style: const TextStyle(fontSize: 11)),
                    visualDensity: VisualDensity.compact,
                    backgroundColor: Colors.white10,
                    side: const BorderSide(color: AppTheme.border),
                  ),
              ],
            ),
          ],
          if (plot.isNotEmpty) ...[
            SizedBox(height: big ? 14 : 10),
            Text(plot,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: AppTheme.textMid,
                    fontSize: big ? 14 : 13,
                    height: 1.45)),
          ] else if (loading) ...[
            const SizedBox(height: 12),
            const SizedBox(width: 160, child: LinearProgressIndicator()),
          ],
          SizedBox(height: big ? 22 : 16),
          if (isDirectory)
            const SizedBox.shrink()
          else if (isSeries)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _PlayButton(
                  pluginId: pluginId,
                  item: item,
                  isSeries: isSeries,
                  big: big,
                  onPlayDefault: onPlay,
                  seasons: seasons,
                ),
                const SizedBox(width: 8),
                MyListButton(
                    pluginId: pluginId,
                    item: item,
                    mediaType: 'series',
                    details: details),
                const SizedBox(width: 8),
                TrailerButton(url: trailerUrlOf(details)),
              ],
            )
          else
            _PlayButton(
              pluginId: pluginId,
              item: item,
              isSeries: isSeries,
              big: big,
              onPlayDefault: onPlay,
              seasons: seasons,
              trailing: [
                const SizedBox(width: 8),
                DownloadButton(
                  pluginId: pluginId,
                  target: DownloadTarget(
                    mediaId: item.id,
                    streamId: '',
                    title: item.title,
                    poster: item.posterUrl,
                  ),
                ),
                const SizedBox(width: 8),
                MyListButton(
                    pluginId: pluginId,
                    item: item,
                    mediaType: 'movie',
                    details: details),
                const SizedBox(width: 8),
                TrailerButton(url: trailerUrlOf(details)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _backBtn(BuildContext context) => IconButton.filledTonal(
        icon: const Icon(Icons.arrow_back),
        onPressed: () => context.canPop() ? context.pop() : context.go('/home'),
      );

  @override
  Widget build(BuildContext context) {
    final posterW = big ? 220.0 : 168.0;

    // No backdrop → don't fake one with a tall black band. Compact top: back
    // button, then poster + info near the top on the plain page ground.
    if (fanart.isEmpty) {
      return Padding(
        padding: EdgeInsets.fromLTRB(pad, 16, pad, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _backBtn(context),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _poster(context, posterW * 0.85),
                const SizedBox(width: 24),
                Expanded(child: _infoCol(context)),
              ],
            ),
          ],
        ),
      );
    }

    final artH = bleedArtHeight(height, MediaQuery.sizeOf(context).width);

    return SizedBox(
      height: height,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: artH,
            child: Stack(fit: StackFit.expand, children: [
              CachedNetworkImage(
                // Web-only, no-op on every other platform — see image_sizing.dart's
                // "ImageRenderMethodForWeb.HttpGet" section for why every
                // CachedNetworkImage call site in the app sets this.
                imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
                imageUrl: backdropSrc(fanart, backdropCacheWidth(context),
                    proxy: true),
                memCacheWidth: backdropCacheWidth(context),
                fit: BoxFit.cover,
                alignment: const Alignment(0, -0.25),
                errorWidget: (_, __, ___) =>
                    const ColoredBox(color: AppTheme.surface),
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    stops: [0.0, 0.6, 1.0],
                    colors: [
                      Color(0xF00D0D1A),
                      Color(0x800D0D1A),
                      Color(0x000D0D1A),
                    ],
                  ),
                ),
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    stops: [0.0, 0.5],
                    colors: [AppTheme.bg, Colors.transparent],
                  ),
                ),
              ),
            ]),
          ),
          Positioned(top: 16, left: 16, child: _backBtn(context)),
          Align(
            alignment: Alignment.bottomLeft,
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, 0, pad, big ? 40 : 28),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _poster(context, posterW),
                  const SizedBox(width: 24),
                  Expanded(child: _infoCol(context)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The main "play" CTA — checks for an existing Continue Watching entry for
/// this series/movie and, if found, resumes it directly instead of
/// delegating to [onPlayDefault] (which always starts from season 1 episode
/// 1, or from 0 for a movie). Best-effort: any failure of the CW lookup
/// silently falls back to [onPlayDefault].
class _PlayButton extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;
  final bool isSeries;
  final bool big;
  final void Function(String? sourceLabel) onPlayDefault;
  // What onPlayDefault plays for a series starts from these — see
  // defaultPlayStreamId (warm ahead of Play).
  final List<SeasonInfo> seasons;

  /// The round buttons beside Play (download, list, trailer): on Play's own
  /// line, so the language chips below don't push them down between the two.
  final List<Widget> trailing;

  const _PlayButton({
    required this.pluginId,
    required this.item,
    required this.isSeries,
    required this.big,
    required this.onPlayDefault,
    this.seasons = const [],
    this.trailing = const [],
  });

  @override
  State<_PlayButton> createState() => _PlayButtonState();
}

class _PlayButtonState extends State<_PlayButton> {
  ContinueWatchingItem? _resume;
  WarmTicket? _warm;
  // A language picked on the chips (LanguageChips) — null: the Play rule's.
  String? _chosenLabel;

  @override
  void initState() {
    super.initState();
    final checked = _checkResume();
    // Resolve ahead of Play what this button will play — the resume row's
    // stream, else what onPlayDefault (the screen's _play) picks.
    _warm = getIt<StreamWarmer>().schedule(widget.pluginId, () async {
      await checked;
      final resume = _resume;
      if (resume != null) return resume.playableID;
      return defaultPlayStreamId(getIt<MediaRepository>(),
          pluginId: widget.pluginId,
          itemId: widget.item.id,
          isSeries: widget.isSeries,
          seasons: widget.seasons);
    });
  }

  @override
  void dispose() {
    _warm?.cancel();
    super.dispose();
  }

  Future<void> _checkResume() async {
    try {
      // Shared with the mobile and TV details pages — see resume_lookup.dart:
      // a movie row is keyed by the stream id that was playing, not by the
      // catalog id, and it sits inside a 100-row window.
      final match = await findResumeEntry(getIt<MediaRepository>(),
          pluginId: widget.pluginId,
          itemId: widget.item.id,
          isSeries: widget.isSeries);
      if (!mounted) return;
      // A "next episode" row parked at ~31s just to clear mycelium's
      // progress_time>=30 filter (see PlaybackProgress.maybeClear) isn't a
      // real resume point — same guard the home Continue Watching card uses.
      // A movie row already passed it inside findResumeEntry.
      final isRealProgress =
          match != null && !(match.totalTime <= 0 && match.progressTime <= 35);
      if (isRealProgress && mounted) setState(() => _resume = match);
    } catch (_) {
      // best-effort — falls back to onPlayDefault
    }
  }

  void _play(BuildContext context) {
    final resume = _resume;
    if (resume == null) {
      widget.onPlayDefault(_chosenLabel);
      return;
    }
    // Same launch as the home Continue Watching card — the shared extra
    // also starts a roll-forward row (stored at ~31 s, not a real resume
    // point) from the top, which this hand-built copy didn't.
    PlayerLaunchGuard.push(
      GoRouter.of(context),
      '/player/${widget.pluginId}/${Uri.encodeComponent(resume.playableID)}',
      extra: continueWatchingPlayerExtra(resume,
          posterFallback: widget.item.posterUrl,
          mediaType: widget.item.mediaType),
    );
  }

  @override
  Widget build(BuildContext context) {
    final resume = _resume;
    final button = FilledButton.icon(
      onPressed: () => _play(context),
      icon: const Icon(Icons.play_arrow_rounded),
      label: Text(
        resume != null
            ? 'Riprendi «${resume.title}»'
            : (widget.isSeries ? 'Riproduci 1ª puntata' : 'Riproduci'),
        overflow: TextOverflow.ellipsis,
      ),
      style: FilledButton.styleFrom(
        backgroundColor: AppTheme.textHigh,
        foregroundColor: AppTheme.bg,
        padding: EdgeInsets.symmetric(
            horizontal: widget.big ? 28 : 22, vertical: widget.big ? 18 : 14),
        textStyle: TextStyle(
            fontFamily: AppTheme.buttonFont,
            fontSize: widget.big ? 15 : 14,
            fontWeight: FontWeight.w700),
      ),
    );
    // Movies: the language versions under the button. A resume keeps the
    // language it was watched in; a series picks per episode.
    final top = widget.trailing.isEmpty
        ? button
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [button, ...widget.trailing],
          );
    if (widget.isSeries || resume != null) return top;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        top,
        LanguageChips(
          pluginId: widget.pluginId,
          mediaId: widget.item.id,
          onChanged: (s) => setState(() => _chosenLabel = s.label),
        ),
      ],
    );
  }
}

class _Title extends StatelessWidget {
  final String text;
  final bool big;
  const _Title(this.text, {required this.big});

  @override
  Widget build(BuildContext context) => Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: AppTheme.textHigh,
          fontSize: big ? 40 : 30,
          fontWeight: FontWeight.w800,
          height: 1.08,
        ),
      );
}

// ── Seasons + episodes ─────────────────────────────────────────────────────

class _DesktopSeasons extends StatefulWidget {
  final List<SeasonInfo> seasons;
  final String pluginId;
  final void Function(SeasonInfo season, List<EpisodeInfo> eps, int index)
      onPlay;
  // For the per-episode download button/sheet — see mobile_details_screen.dart's
  // _Seasons (identical fields/reasoning, same contract).
  final String seriesId;
  final String seriesTitle;
  final String seriesPosterFallback;

  const _DesktopSeasons({
    required this.seasons,
    required this.pluginId,
    required this.onPlay,
    required this.seriesId,
    required this.seriesTitle,
    required this.seriesPosterFallback,
  });

  @override
  State<_DesktopSeasons> createState() => _DesktopSeasonsState();
}

class _DesktopSeasonsState extends State<_DesktopSeasons> {
  static const _pageSize = 24;
  int _sel = 0;
  int _shown = _pageSize;
  final _cache = <String, List<EpisodeInfo>>{};
  // Seasons whose last Browse failed — never cached as an empty list, which
  // would make _load's containsKey guard refuse to fetch them again.
  final _failed = <String>{};
  bool _busy = false;
  ScrollPosition? _scrollPos;

  @override
  void initState() {
    super.initState();
    _load(widget.seasons.first);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Grow the visible window as the page scrolls toward the bottom — no
    // "load more" button, and the cap keeps a 1000-episode season from
    // building every card at once.
    final pos = Scrollable.maybeOf(context)?.position;
    if (pos != _scrollPos) {
      _scrollPos?.removeListener(_onScroll);
      _scrollPos = pos;
      _scrollPos?.addListener(_onScroll);
    }
  }

  @override
  void dispose() {
    _scrollPos?.removeListener(_onScroll);
    super.dispose();
  }

  DownloadTarget _episodeTarget(EpisodeInfo e) => DownloadTarget(
        mediaId: e.id,
        streamId: '',
        parentId: widget.seriesId,
        title: e.title,
        seriesTitle: widget.seriesTitle,
        poster: e.thumbnailUrl.isNotEmpty
            ? e.thumbnailUrl
            : widget.seriesPosterFallback,
        seasonNumber: e.seasonNumber,
        episodeNumber: e.episodeNumber,
      );

  DownloadBatchCandidate _episodeCandidate(EpisodeInfo e) =>
      DownloadBatchCandidate(
        mediaId: e.id,
        parentId: widget.seriesId,
        title: e.title,
        seriesTitle: widget.seriesTitle,
        poster: e.thumbnailUrl.isNotEmpty
            ? e.thumbnailUrl
            : widget.seriesPosterFallback,
        seasonNumber: e.seasonNumber,
        episodeNumber: e.episodeNumber,
      );

  /// See mobile_details_screen.dart's _SeasonsState._batchGroupsFrom —
  /// identical reasoning ("Scarica la stagione" / "i prossimi N episodi",
  /// contract: "per le serie"). [seasonCandidates] is the whole season's list,
  /// built once per build and shared by every card: rebuilding it inside the
  /// grid's itemBuilder cost one full-season list per shown episode. Nothing
  /// downstream mutates it (the options sheet only reads candidates).
  List<DownloadBatchGroup> _batchGroupsFrom(
    List<EpisodeInfo> eps,
    int i,
    List<DownloadBatchCandidate> seasonCandidates,
  ) {
    final groups = <DownloadBatchGroup>[];
    if (eps.length > 1) {
      groups.add(DownloadBatchGroup(
        label: 'Scarica la stagione (${eps.length} episodi)',
        candidates: seasonCandidates,
      ));
    }
    final remaining = eps.length - i;
    if (remaining > 1) {
      final n = remaining < 5 ? remaining : 5;
      groups.add(DownloadBatchGroup(
        label: 'Scarica i prossimi $n episodi',
        candidates: eps.sublist(i, i + n).map(_episodeCandidate).toList(),
      ));
    }
    return groups;
  }

  void _onScroll() => _maybeGrow();

  /// Reveal another batch if the page is scrolled near the bottom OR isn't
  /// scrollable at all yet (short page — e.g. a series with no backdrop and
  /// only a handful of episodes, where there is no scroll event to react
  /// to). Loops per frame until the list either fills past the viewport or
  /// every episode is shown.
  void _maybeGrow() {
    if (!mounted) return;
    final eps = _cache[widget.seasons[_sel].directoryId] ?? const [];
    if (_shown >= eps.length) return;
    final pos = _scrollPos;
    final notScrollable =
        pos == null || !pos.hasContentDimensions || pos.maxScrollExtent <= 4;
    final nearBottom = pos != null &&
        pos.hasContentDimensions &&
        pos.pixels >= pos.maxScrollExtent - 900;
    if (notScrollable || nearBottom) {
      setState(() => _shown = (_shown + _pageSize).clamp(0, eps.length));
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeGrow());
    }
  }

  Future<void> _load(SeasonInfo s) async {
    if (_cache.containsKey(s.directoryId)) return;
    setState(() {
      _busy = true;
      _failed.remove(s.directoryId);
    });
    try {
      final b = await getIt<MediaRepository>()
          .browse(widget.pluginId, s.directoryId, '', cache: true);
      // Episodes first, items as fallback — a plugin that does not tag its
      // season's rows as episodes answers on `items` (the same rule as the
      // TV series page's _loadSeason and episodesOf): reading `episodes`
      // alone left the grid on «Nessun episodio.» with nothing to tap.
      _cache[s.directoryId] = b.episodes.isNotEmpty
          ? b.episodes
          : [
              for (final i in b.items)
                if (!i.isDir)
                  EpisodeInfo(
                    id: i.id,
                    title: i.title,
                    episodeNumber: i.episodeNumber,
                    seasonNumber: i.seasonNumber,
                    thumbnailUrl: i.posterUrl,
                  )
            ];
    } catch (_) {
      _failed.add(s.directoryId);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        WidgetsBinding.instance.addPostFrameCallback((_) => _maybeGrow());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final season = widget.seasons[_sel];
    final eps = _cache[season.directoryId] ?? const [];
    final shown = eps.take(_shown).toList();
    // Built once per build, outside the grid's itemBuilder: the whole-season
    // candidate list is the same for every card, and the grid builds all
    // shown ones in a single pass (shrinkWrap, no culling), so rebuilding it
    // per card cost one full-season list per shown episode.
    final List<DownloadBatchCandidate> seasonCandidates =
        eps.length > 1 ? eps.map(_episodeCandidate).toList() : const [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 8, bottom: 12),
          child: Text('Episodi',
              style: TextStyle(
                  color: AppTheme.textHigh,
                  fontSize: 20,
                  fontWeight: FontWeight.w700)),
        ),
        if (widget.seasons.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < widget.seasons.length; i++)
                  ChoiceChip(
                    label: Text(seasonLabelOf(widget.seasons[i], i)),
                    selected: i == _sel,
                    showCheckmark: false,
                    onSelected: (_) {
                      setState(() {
                        _sel = i;
                        _shown = _pageSize;
                      });
                      _load(widget.seasons[i]);
                    },
                  ),
              ],
            ),
          ),
        if (_busy && eps.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_failed.contains(season.directoryId))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                // Not the SnackBar's "Impossibile caricare gli episodi: ..."
                // wording: both can be on screen at once (a failing Play over
                // a failed season) and they are different failures.
                const Expanded(
                  child: Text('Stagione non caricata.',
                      style: TextStyle(color: AppTheme.textMid)),
                ),
                TextButton.icon(
                  onPressed: () => _load(season),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Riprova'),
                ),
              ],
            ),
          )
        else if (eps.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('Nessun episodio.',
                style: TextStyle(color: AppTheme.textMid)),
          )
        else ...[
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 420,
              mainAxisExtent: 128,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
            ),
            itemCount: shown.length,
            itemBuilder: (_, i) => _EpisodeCard(
              ep: shown[i],
              index: i,
              onPlay: () => widget.onPlay(season, eps, i),
              pluginId: widget.pluginId,
              target: _episodeTarget(shown[i]),
              batchGroups: _batchGroupsFrom(eps, i, seasonCandidates),
            ),
          ),
          if (eps.length > _shown)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _EpisodeCard extends StatefulWidget {
  final EpisodeInfo ep;
  final int index;
  final VoidCallback onPlay;
  final String pluginId;
  final DownloadTarget target;
  final List<DownloadBatchGroup> batchGroups;
  const _EpisodeCard({
    required this.ep,
    required this.index,
    required this.onPlay,
    required this.pluginId,
    required this.target,
    required this.batchGroups,
  });

  @override
  State<_EpisodeCard> createState() => _EpisodeCardState();
}

class _EpisodeCardState extends State<_EpisodeCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final ep = widget.ep;
    final n = ep.episodeNumber > 0 ? ep.episodeNumber : widget.index + 1;
    final kind = episodeKindLabel(ep.extra['filler']);
    final lang = ep.extra['lang'] ?? '';
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onPlay,
        child: Container(
          decoration: BoxDecoration(
            color: _hover ? Colors.white10 : AppTheme.surface,
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 176,
                  height: 99,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ep.thumbnailUrl.isNotEmpty
                          ? CachedNetworkImage(
                              // Web-only, no-op on every other platform — see image_sizing.dart's
                              // "ImageRenderMethodForWeb.HttpGet" section for why every
                              // CachedNetworkImage call site in the app sets this.
                              imageRenderMethodForWeb:
                                  ImageRenderMethodForWeb.HttpGet,
                              imageUrl: posterSrc(
                                  ep.thumbnailUrl, cacheWidthFor(context, 176),
                                  proxy: true),
                              memCacheWidth: cacheWidthFor(context, 176),
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) =>
                                  const ColoredBox(color: AppTheme.surface2),
                            )
                          : const ColoredBox(color: AppTheme.surface2),
                      if (_hover)
                        const ColoredBox(
                          color: Colors.black38,
                          child: Center(
                            child: Icon(Icons.play_arrow_rounded,
                                color: Colors.white, size: 34),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text('$n. ${ep.title}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AppTheme.textHigh,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600)),
                    // Filler/Riassunto and the episode's own language
                    // versions, when the plugin says (JAP on an episode not
                    // dubbed yet, …).
                    if (kind.isNotEmpty || languageBadges(lang).isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(children: [
                          if (kind.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Text(kind,
                                  style: const TextStyle(
                                      color: kEpisodeKindColor,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600)),
                            ),
                          if (languageBadges(lang).isNotEmpty)
                            LanguageBadgePill(lang: lang),
                        ]),
                      ),
                    if (ep.plot.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(ep.plot,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: AppTheme.textLow,
                              fontSize: 11.5,
                              height: 1.3)),
                    ],
                  ],
                ),
              ),
              DownloadButton(
                pluginId: widget.pluginId,
                target: widget.target,
                batchGroups: widget.batchGroups,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A plain folder's own contents. `/browse/<plugin>/<id>` — the route a card,
/// a hero or the quick-info panel pushes for an `is_dir` item — builds this
/// screen, and GetDetails answers a folder with the bare item, so the children
/// only come from Browse(): the call the TV/mobile browse screen makes.
class _DesktopDirectoryGrid extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;

  const _DesktopDirectoryGrid({
    required this.pluginId,
    required this.item,
  });

  @override
  State<_DesktopDirectoryGrid> createState() => _DesktopDirectoryGridState();
}

class _DesktopDirectoryGridState extends State<_DesktopDirectoryGrid> {
  List<CatalogItem> _items = const [];
  bool _busy = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final b = await getIt<MediaRepository>()
          .browse(widget.pluginId, widget.item.id, '', cache: true);
      if (!mounted) return;
      setState(() {
        // Episodes first, items as fallback — the same rule every other
        // Browse() consumer follows (DiscoveryBloc's LoadBrowseEvent): a
        // folder with no seasons answers on the `episodes` channel with an
        // empty `items`.
        _items = b.episodes.isNotEmpty
            ? [
                for (final e in b.episodes)
                  CatalogItem(
                    id: e.id,
                    title: e.title,
                    mediaType: 'episode',
                    posterUrl: e.thumbnailUrl,
                    extra: e.extra.entries,
                  )
              ]
            : b.items;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    const cardW = 150.0;
    const capSize = 13.0;
    const gap = 14.0;
    final capH = captionBoxHeight(context, capSize);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 8, bottom: 12),
          child: Text('Contenuti',
              style: TextStyle(
                  color: AppTheme.textHigh,
                  fontSize: 20,
                  fontWeight: FontWeight.w700)),
        ),
        if (_busy)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_failed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                // Not the SnackBar's "Impossibile caricare gli episodi: ..."
                // wording: the two failures are different.
                const Expanded(
                  child: Text('Contenuto non caricato.',
                      style: TextStyle(color: AppTheme.textMid)),
                ),
                TextButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Riprova'),
                ),
              ],
            ),
          )
        else if (_items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('Nessun contenuto.',
                style: TextStyle(color: AppTheme.textMid)),
          )
        else
          LayoutBuilder(builder: (context, c) {
            final cols =
                ((c.maxWidth + gap) / (cardW + gap)).floor().clamp(1, 12);
            final cellW =
                ((c.maxWidth - gap * (cols - 1)) / cols).clamp(90.0, cardW);
            // + 8 gap + 24 headroom so the card's hover scale / shadow isn't
            // clipped, as in the home rows.
            final rowH = cellW * 3 / 2 + 8 + capH + 24;
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                mainAxisExtent: rowH,
                mainAxisSpacing: gap,
                crossAxisSpacing: gap,
              ),
              itemCount: _items.length,
              // A nested folder card pushes '/browse/...' again, so the grid
              // is what makes a whole folder tree reachable on desktop.
              itemBuilder: (_, i) => DesktopCard(
                pluginId: widget.pluginId,
                item: _items[i],
                width: cellW,
                titleSize: capSize,
                captionHeight: capH,
              ),
            );
          }),
      ],
    );
  }
}

// ── Related / Similar ──────────────────────────────────────────────────────

class _RelatedRows extends StatelessWidget {
  final String pluginId;
  final DetailsResponse? details;
  const _RelatedRows({required this.pluginId, required this.details});

  List<Map<String, dynamic>> _decode(String raw) {
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final ex = details?.item.extra;
    if (ex == null) return const SizedBox.shrink();
    final related = _decode(ex['related'] ?? '');
    final similar = _decode(ex['similar'] ?? '');
    if (related.isEmpty && similar.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (related.isNotEmpty) _section(context, 'Correlati', related),
        if (similar.isNotEmpty) _section(context, 'Simili', similar),
      ],
    );
  }

  Widget _section(
      BuildContext context, String title, List<Map<String, dynamic>> items) {
    const cardW = 150.0;
    const capSize = 13.0;
    final capH = captionBoxHeight(context, capSize);
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(
                  color: AppTheme.textHigh,
                  fontSize: 20,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          SizedBox(
            height: cardW * 3 / 2 + 8 + capH + 24,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 14),
              itemBuilder: (_, i) {
                final e = items[i];
                final id = (e['id'] as String?) ?? '';
                final t = (e['title'] as String?) ?? '';
                final poster = (e['poster'] as String?) ?? '';
                return Center(
                  child: _RelatedCard(
                    width: cardW,
                    title: t,
                    poster: poster,
                    captionHeight: capH,
                    captionSize: capSize,
                    onTap: id.isEmpty
                        ? null
                        : () => context.push(
                            '/details/$pluginId/${Uri.encodeComponent(id)}'),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RelatedCard extends StatefulWidget {
  final double width;
  final String title;
  final String poster;
  final double captionHeight;
  final double captionSize;
  final VoidCallback? onTap;
  const _RelatedCard({
    required this.width,
    required this.title,
    required this.poster,
    required this.captionHeight,
    required this.captionSize,
    required this.onTap,
  });

  @override
  State<_RelatedCard> createState() => _RelatedCardState();
}

class _RelatedCardState extends State<_RelatedCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.width,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedScale(
                scale: _hover ? 1.05 : 1,
                duration: motionDuration(const Duration(milliseconds: 130)),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: AspectRatio(
                    aspectRatio: 2 / 3,
                    child: widget.poster.isNotEmpty
                        ? CachedNetworkImage(
                            // Web-only, no-op on every other platform — see image_sizing.dart's
                            // "ImageRenderMethodForWeb.HttpGet" section for why every
                            // CachedNetworkImage call site in the app sets this.
                            imageRenderMethodForWeb:
                                ImageRenderMethodForWeb.HttpGet,
                            imageUrl: posterSrc(widget.poster,
                                cacheWidthFor(context, widget.width),
                                proxy: true),
                            memCacheWidth: cacheWidthFor(context, widget.width),
                            fit: BoxFit.cover,
                            errorWidget: (_, __, ___) =>
                                const ColoredBox(color: AppTheme.surface2),
                          )
                        : const ColoredBox(color: AppTheme.surface2),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: widget.captionHeight,
                child: Text(widget.title,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: _hover ? AppTheme.textHigh : AppTheme.textMid,
                        fontSize: widget.captionSize,
                        height: 1.3)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Error extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _Error({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        ErrorRetryView(
          title: 'Impossibile caricare il contenuto',
          detail: message,
          onRetry: onRetry,
        ),
        Positioned(
          top: 16,
          left: 16,
          child: IconButton.filledTonal(
            icon: const Icon(Icons.arrow_back),
            onPressed: () =>
                context.canPop() ? context.pop() : context.go('/home'),
          ),
        ),
      ],
    );
  }
}
