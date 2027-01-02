import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../core/motion.dart';
import '../core/di/injection.dart';
import '../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../core/theme/app_theme.dart';
import '../core/utils/image_sizing.dart';
import '../core/utils/media_type.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_event.dart';
import '../features/auth/friendly_error.dart';
import '../features/media/bloc/continue_watching_bloc.dart';
import '../features/media/bloc/continue_watching_event.dart';
import '../features/media/bloc/continue_watching_state.dart';
import '../features/media/bloc/discovery_bloc.dart';
import '../features/media/bloc/discovery_event.dart';
import '../features/media/presentation/live_rows_refresher.dart';
import '../features/media/bloc/discovery_state.dart';
import '../features/media/paging.dart';
import '../features/media/catalog_ranking.dart';
import '../shared/widgets/more_items_tile.dart';
import '../shared/widgets/card_badge.dart';
import '../shared/widgets/rank_number.dart';
import '../features/media/data/continue_watching_item.dart';
import '../features/media/data/media_repository.dart';
import '../features/media/new_episodes.dart';
import '../features/audio/presentation/audio_home.dart';
import '../features/media/plugin_kinds.dart';
import '../features/player/continue_watching_launch.dart';
import '../features/player/episode_poster.dart' show episodeBadge;
import '../features/player/resolve_and_play.dart' show PlayerLaunchGuard;
import '../shared/responsive.dart';
import 'widgets/desktop_card.dart';
import 'widgets/desktop_dialogs.dart';
import 'widgets/desktop_hero.dart';
import 'widgets/desktop_top_bar.dart';
import 'widgets/media_row.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

/// Home for the active plugin: a wide hero + horizontal rows (Continue
/// watching, then each catalog). One [DiscoveryBloc] per catalog, reconciled
/// on plugin/catalog change — same pattern as the mobile home.
class DesktopHomeScreen extends StatefulWidget {
  final PluginInfo plugin;
  // The shell holds this pane mounted in an `IndexedStack`, so neither
  // AppLifecycleReactor.isBackgrounded nor ModalRoute.isCurrent can tell
  // whether it is the one on screen — the shell says so (as MobileHomeScreen
  // does), and the live refresher stops polling while it isn't.
  final bool visible;

  /// The computer app, as in DesktopShell.app: the music and podcast homes,
  /// a lower hero, the cards right under their titles.
  final bool app;
  const DesktopHomeScreen(
      {super.key, required this.plugin, this.visible = true, this.app = false});

  @override
  State<DesktopHomeScreen> createState() => _DesktopHomeScreenState();
}

class _DesktopHomeScreenState extends State<DesktopHomeScreen> {
  final _blocs = <String, DiscoveryBloc>{};

  List<CatalogDef> get _catalogs => widget.plugin.catalogs;

  CatalogDef? get _heroCatalog {
    // Songs and podcasts have no backdrop to fill the film hero with.
    if (PluginKinds.of(widget.plugin) != MediaKind.standard) return null;
    for (final c in _catalogs) {
      // The "Nuovi episodi" row rides in as a catalog of its own, but it is
      // a row: on a live-first plugin it sits ahead of the plugin's own
      // catalogs, and empty (the usual case) as hero it leaves the tall blank
      // box instead of that first on-demand item.
      if (c.type != 'live' &&
          !isNewEpisodesCatalog(c.id) &&
          !c.disableHeroBackground) {
        return c;
      }
    }
    return null;
  }

  // Live rows re-fetched every minute while this page is on screen.
  late final _liveRefresher = LiveRowsRefresher(
    context: () => context,
    refresh: (cat) => _blocs[cat.id]?.add(RefreshCatalogEvent(
      pluginId: widget.plugin.pluginId,
      catalogId: cat.id,
      cacheTtlSeconds: cat.cacheTtlSeconds,
    )),
  );

  @override
  void initState() {
    super.initState();
    _syncBlocs();
    _liveRefresher.setVisible(widget.visible);
    _liveRefresher.watch(_catalogs);
  }

  @override
  void didUpdateWidget(DesktopHomeScreen old) {
    super.didUpdateWidget(old);
    _syncBlocs();
    if (old.plugin != widget.plugin) _liveRefresher.watch(_catalogs);
    _liveRefresher.setVisible(widget.visible);
  }

  @override
  void dispose() {
    _liveRefresher.dispose();
    for (final b in _blocs.values) {
      b.close();
    }
    super.dispose();
  }

  void _syncBlocs() {
    final wanted = _catalogs.map((c) => c.id).toSet();
    for (final gone in _blocs.keys.where((k) => !wanted.contains(k)).toList()) {
      _blocs.remove(gone)?.close();
    }
    for (final c in _catalogs) {
      if (_blocs.containsKey(c.id)) continue;
      _blocs[c.id] = DiscoveryBloc(
        getIt<MediaRepository>(),
        onSessionExpired: () =>
            getIt<AuthBloc>().add(const SessionExpiredEvent()),
        onProfileLocked: dispatchProfileLocked,
      )..add(LoadCatalogEvent(
          pluginId: widget.plugin.pluginId,
          catalogId: c.id,
          cacheTtlSeconds: c.cacheTtlSeconds,
        ));
    }
  }

  Future<void> _refresh() async {
    context.read<ContinueWatchingBloc>().add(const LoadContinueWatchingEvent());
    for (final c in _catalogs) {
      _blocs[c.id]?.add(LoadCatalogEvent(
        pluginId: widget.plugin.pluginId,
        catalogId: c.id,
        cacheTtlSeconds: c.cacheTtlSeconds,
        forceRefresh: true,
      ));
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.plugin;
    final notReady = _notReadyCopy(p);
    if (notReady != null) {
      return _CenteredNotice(
          icon: notReady.$1, title: notReady.$2, sub: notReady.$3);
    }

    if (widget.app && PluginKinds.of(p) != MediaKind.standard) {
      return AudioHome(plugin: p, blocs: _blocs, onRefresh: _refresh);
    }

    final hero = _heroCatalog;
    final app = widget.app;
    // The window's height, not the pane's: the player bar coming in under it
    // would pull the whole page up.
    final appHeroHeight =
        (MediaQuery.sizeOf(context).height * .48).clamp(340.0, 640.0);

    return ResponsiveBuilder(
      builder: (context, bp, c) {
        final gutter = app ? DesktopTopBar.edge : bp.gutter;
        return RefreshIndicator(
          onRefresh: _refresh,
          edgeOffset: 0,
          // Lazy: one list item per row, built only as it nears the
          // screen. All rows in one Column built and laid out every row of
          // the plugin at once, again for each catalog that arrived (30-45
          // ms frames on every plugin switch on an integrated GPU).
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 40),
            itemCount: _catalogs.length + 2,
            itemBuilder: (context, i) {
              if (i == 0) {
                if (hero == null) return const SizedBox.shrink();
                return BlocBuilder<DiscoveryBloc, DiscoveryState>(
                  bloc: _blocs[hero.id],
                  builder: (context, s) {
                    if (s is DiscoveryLoaded && s.items.isNotEmpty) {
                      return DesktopHero(
                        pluginId: p.pluginId,
                        item: s.items.first,
                        bp: bp,
                        height: app
                            ? appHeroHeight
                            : (c.maxHeight * 0.62).clamp(440.0, 760.0),
                        app: app,
                      );
                    }
                    if (app) return DesktopHero.placeholder(appHeroHeight);
                    return SizedBox(
                      height: (c.maxHeight * 0.62).clamp(420.0, 720.0),
                      child: const ColoredBox(color: AppTheme.surface),
                    );
                  },
                );
              }
              if (i == 1) {
                return _MaxWidth(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: _CwRow(
                        pluginId: p.pluginId,
                        bp: bp,
                        gutter: gutter,
                        tight: app),
                  ),
                );
              }
              final cat = _catalogs[i - 2];
              return _MaxWidth(
                child: _CatalogRowView(
                  key: ValueKey(cat.id),
                  pluginId: p.pluginId,
                  def: cat,
                  bloc: _blocs[cat.id]!,
                  skipFirst: cat.id == hero?.id,
                  bp: bp,
                  gutter: gutter,
                  tight: app,
                ),
              );
            },
          ),
        );
      },
    );
  }

  (IconData, String, String)? _notReadyCopy(PluginInfo p) {
    if (p.needsConfig) {
      return (
        Icons.settings_outlined,
        'Configurazione richiesta',
        'Configura ${p.name} dal pannello admin.'
      );
    }
    if (p.statusLabel == 'syncing') {
      return (
        Icons.sync_rounded,
        'Sincronizzazione in corso…',
        p.statusDetail.isNotEmpty
            ? p.statusDetail
            : '${p.name} sta sincronizzando i contenuti.'
      );
    }
    if (p.statusLabel == 'error') {
      return (
        Icons.error_outline_rounded,
        'Errore plugin',
        p.statusDetail.isNotEmpty
            ? p.statusDetail
            : '${p.name} ha segnalato un errore.'
      );
    }
    if (_catalogs.isEmpty) {
      return (
        Icons.inbox_outlined,
        'Nessun contenuto',
        'Questo plugin non espone cataloghi.'
      );
    }
    return null;
  }
}

/// Clamp row content to a sane max width and pin it to the LEFT — so the
/// rows line up with the hero's copy instead of drifting to screen centre
/// on a wide monitor.
class _MaxWidth extends StatelessWidget {
  final Widget child;
  const _MaxWidth({required this.child});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kMaxContentWidth),
        child: child,
      ),
    );
  }
}

class _CatalogRowView extends StatelessWidget {
  final String pluginId;
  final CatalogDef def;
  final DiscoveryBloc bloc;
  final bool skipFirst;
  final Breakpoint bp;
  final double gutter;
  final bool tight;

  const _CatalogRowView({
    super.key,
    required this.pluginId,
    required this.def,
    required this.bloc,
    required this.skipFirst,
    required this.bp,
    required this.gutter,
    required this.tight,
  });

  @override
  Widget build(BuildContext context) {
    final landscape = def.cardLayout == 'landscape' || def.type == 'live';
    final cardW = landscape ? bp.cardWidth * 1.8 : bp.cardWidth;
    final imgH = landscape ? cardW * 9 / 16 : cardW * 3 / 2;
    final capH = captionBoxHeight(context, bp.cardTitleSize);
    // + 8 gap + 24 headroom so the hover scale / shadow isn't clipped.
    final rowH = imgH + 8 + capH + (tight ? 8 : 24);
    // A Top 10: the first kRankedMaxItems, each beside its number, no more
    // pages — and its #1 stays even when the hero shows it too.
    final ranked = isRankedCatalog(def);
    final slotW = ranked ? rankedSlotWidth(cardW) : cardW;

    return BlocBuilder<DiscoveryBloc, DiscoveryState>(
      bloc: bloc,
      builder: (context, s) {
        if (s is! DiscoveryLoaded) {
          // A failed load used to render nothing at all: with the server down
          // the row simply vanished from the home, no message and no way back
          // (the mobile home says both — _RowErrorBody in
          // mobile_home_screen.dart). DiscoveryBloc retries on its own now, so
          // this is what the user reads while the server is still down, and
          // «Riprova» is what they can do about it.
          if (s is DiscoveryError) {
            return Padding(
              padding: const EdgeInsets.only(top: 22),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded,
                      color: AppTheme.textLow, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      friendlyOperationErrorMessage(s.errorCode),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: AppTheme.textMid, fontSize: 13),
                    ),
                  ),
                  TextButton(
                    onPressed: () => bloc.add(LoadCatalogEvent(
                      pluginId: pluginId,
                      catalogId: def.id,
                      cacheTtlSeconds: def.cacheTtlSeconds,
                    )),
                    child: const Text('Riprova'),
                  ),
                ],
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.only(top: 22),
            child: SizedBox(
              height: rowH,
              child: _SkeletonRow(cardW: cardW, gutter: gutter),
            ),
          );
        }
        var items = s.items;
        if (ranked) {
          items = items.take(kRankedMaxItems).toList();
        } else if (skipFirst && items.isNotEmpty) {
          items = items.sublist(1);
        }
        if (items.isEmpty) return const SizedBox.shrink();
        // Further pages load by themselves as the row is scrolled (the list
        // builds cards just before they show), up to kHomeRowMaxItems.
        final more = !ranked && showsMoreSlot(s, cap: kHomeRowMaxItems);
        void loadMore() => bloc
            .add(LoadMoreCatalogEvent(pluginId: pluginId, catalogId: def.id));
        return Padding(
          padding: const EdgeInsets.only(top: 22),
          child: MediaRow(
            title: def.name,
            tight: tight,
            rowHeight: rowH,
            pageStep: slotW + 14,
            gutter: gutter,
            titleSize: bp.rowTitleSize,
            itemCount: items.length + (more ? 1 : 0),
            itemBuilder: (_, i) {
              if (!ranked &&
                  nearEnd(i, items.length) &&
                  canAutoLoadMore(s, cap: kHomeRowMaxItems)) {
                loadMore();
              }
              if (i >= items.length) {
                return MoreItemsTile(
                  width: cardW,
                  landscape: landscape,
                  failed: s.loadMoreFailed,
                  onRetry: loadMore,
                );
              }
              final card = DesktopCard(
                pluginId: pluginId,
                item: items[i],
                width: cardW,
                landscape: landscape,
                titleSize: bp.cardTitleSize,
                captionHeight: capH,
              );
              return ranked
                  ? RankedCardSlot(
                      rank: rankFor(catalogItemRank(items[i]), i),
                      cardWidth: cardW,
                      cardHeight: imgH,
                      card: card)
                  : card;
            },
          ),
        );
      },
    );
  }
}

class _CwRow extends StatelessWidget {
  final String pluginId;
  final Breakpoint bp;
  final double gutter;
  final bool tight;
  const _CwRow(
      {required this.pluginId,
      required this.bp,
      required this.gutter,
      required this.tight});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ContinueWatchingBloc, ContinueWatchingState>(
      builder: (context, s) {
        if (s is! ContinueWatchingLoaded) return const SizedBox.shrink();
        final items = s.items.where((i) => i.providerID == pluginId).toList();
        if (items.isEmpty) return const SizedBox.shrink();
        final cardW = bp.cardWidth * 1.8;
        // 16:9 art + 1-line caption + gap + hover headroom.
        final rowH = cardW * 9 / 16 +
            8 +
            MediaQuery.textScalerOf(context).scale(13) * 1.3 +
            (tight ? 8 : 24);
        return Padding(
          padding: const EdgeInsets.only(top: 22),
          child: MediaRow(
            title: 'Continua a guardare',
            tight: tight,
            rowHeight: rowH,
            pageStep: cardW + 14,
            gutter: gutter,
            titleSize: bp.rowTitleSize,
            itemCount: items.length,
            itemBuilder: (ctx, i) {
              final it = items[i];
              // "S{x} · E{y}" rides on the same single-line caption this
              // tile has room for, rather than adding a new row — see
              // episode_poster.dart's episodeBadge().
              final badge = episodeBadge(it.seasonNumber, it.episodeNumber,
                  numbering: it.episodeNumbering);
              final baseTitle =
                  it.showTitle.isNotEmpty ? it.showTitle : it.title;
              return _CwTile(
                width: cardW,
                title: badge.isEmpty ? baseTitle : '$baseTitle · $badge',
                poster: it.poster,
                fraction: it.progressFraction,
                badge: it.badge,
                onResume: () => _resume(ctx, it),
                onDetails: () => _details(ctx, it),
                onRemove: () => _remove(ctx, it),
              );
            },
          ),
        );
      },
    );
  }

  // Same launch as the TV/mobile Continue Watching cards: the shared extra
  // (plot/rating/genres/year/duration were missing from this hand-built
  // copy, so a desktop/web resume rewrote the row without them) and the
  // one-launch-at-a-time guard (a double click opened two players).
  void _resume(BuildContext context, ContinueWatchingItem it) =>
      PlayerLaunchGuard.push(
        GoRouter.of(context),
        '/player/${it.providerID}/${Uri.encodeComponent(it.playableID)}',
        extra: continueWatchingPlayerExtra(it),
      );

  // The same quick-info panel as a card's right click (plot, genres…), as
  // the TV's "Dettagli"; its "Episodi" / "Vai ai dettagli" opens the page.
  void _details(BuildContext context, ContinueWatchingItem it) {
    // For an episode, parentID resolves to the series; movies use the id.
    final series = it.parentID.isNotEmpty;
    showDesktopItemDialog(
      context,
      it.providerID,
      CatalogItem(
        id: series ? it.parentID : it.playableID,
        title: it.showTitle.isNotEmpty ? it.showTitle : it.title,
        isDir: PluginKinds.isAudio(it.providerID) && series,
        mediaType: PluginKinds.isAudio(it.providerID)
            ? 'podcast'
            : series
                ? 'series'
                : 'movie',
      ),
    );
  }

  // Waits for the repository's answer: on a dead session or a profile locked
  // elsewhere the removal is refused and the bloc puts the card back, so a
  // "removed" confirmation there would be a lie.
  Future<void> _remove(BuildContext context, ContinueWatchingItem it) async {
    final outcome = Completer<bool>();
    context.read<ContinueWatchingBloc>().add(RemoveContinueWatchingEvent(
        it.providerID, it.playableID,
        outcome: outcome));
    final ok = await outcome.future;
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          ok ? 'Rimosso da Continua a guardare' : 'Rimozione non riuscita'),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 2),
    ));
  }
}

class _CwTile extends StatefulWidget {
  final double width;
  final String title;
  final String poster;
  final double fraction;
  final String badge;
  final VoidCallback onResume;
  final VoidCallback onDetails;
  final VoidCallback onRemove;
  const _CwTile({
    required this.width,
    required this.title,
    required this.poster,
    required this.fraction,
    this.badge = '',
    required this.onResume,
    required this.onDetails,
    required this.onRemove,
  });

  @override
  State<_CwTile> createState() => _CwTileState();
}

class _CwTileState extends State<_CwTile> {
  bool _hover = false;

  Future<void> _menu() async {
    final picked = await showDesktopActionDialog(
      context,
      title: widget.title,
      actions: const [
        DesktopAction('resume', Icons.play_arrow_rounded, 'Riprendi'),
        DesktopAction('details', Icons.info_outline_rounded, 'Dettagli'),
        DesktopAction('remove', Icons.delete_outline_rounded,
            'Rimuovi da Continua a guardare',
            danger: true),
      ],
    );
    switch (picked) {
      case 'resume':
        widget.onResume();
      case 'details':
        widget.onDetails();
      case 'remove':
        widget.onRemove();
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.width,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onResume,
          onSecondaryTap: _menu,
          onLongPress: _menu, // touch: no right-click (see desktop_card.dart)
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedScale(
                scale: _hover ? 1.04 : 1,
                duration: motionDuration(const Duration(milliseconds: 130)),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        widget.poster.isNotEmpty
                            ? CachedNetworkImage(
                                // Web-only, no-op on every other platform — see image_sizing.dart's
                                // "ImageRenderMethodForWeb.HttpGet" section for why every
                                // CachedNetworkImage call site in the app sets this.
                                imageRenderMethodForWeb:
                                    ImageRenderMethodForWeb.HttpGet,
                                imageUrl: posterSrc(widget.poster,
                                    cacheWidthFor(context, widget.width),
                                    proxy: true),
                                memCacheWidth:
                                    cacheWidthFor(context, widget.width),
                                fit: BoxFit.cover,
                                placeholder: (_, __) =>
                                    const ColoredBox(color: AppTheme.surface2),
                                errorWidget: (_, __, ___) =>
                                    const ColoredBox(color: AppTheme.surface2))
                            : const ColoredBox(color: AppTheme.surface2),
                        const Center(
                          child: Icon(Icons.play_circle_fill_rounded,
                              color: Colors.white70, size: 42),
                        ),
                        ...cardBadgeOverlay(widget.badge, top: true),
                        if (_hover)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: GestureDetector(
                              onTap: _menu,
                              child: Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.black.withValues(alpha: 0.6),
                                  border: Border.all(color: Colors.white24),
                                ),
                                child: const Icon(Icons.more_horiz_rounded,
                                    size: 16, color: AppTheme.textHigh),
                              ),
                            ),
                          ),
                        if (widget.fraction > 0)
                          Align(
                            alignment: Alignment.bottomCenter,
                            child: LinearProgressIndicator(
                              value: widget.fraction,
                              minHeight: 3,
                              backgroundColor: Colors.black45,
                              color: AppTheme.primary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(widget.title,
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: _hover ? AppTheme.textHigh : AppTheme.textMid,
                      fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SkeletonRow extends StatelessWidget {
  final double cardW;
  final double gutter;
  const _SkeletonRow({required this.cardW, required this.gutter});

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: gutter),
      itemCount: 6,
      separatorBuilder: (_, __) => const SizedBox(width: 14),
      itemBuilder: (_, __) => Container(
        width: cardW,
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(10),
        ),
      ),
    );
  }
}

class _CenteredNotice extends StatelessWidget {
  final IconData icon;
  final String title;
  final String sub;
  const _CenteredNotice(
      {required this.icon, required this.title, required this.sub});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 52, color: AppTheme.textLow),
            const SizedBox(height: 16),
            Text(title,
                style: const TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 18,
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(sub,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.textMid)),
          ],
        ),
      ),
    );
  }
}
