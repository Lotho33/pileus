import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/motion.dart';
import '../features/remote/remote_cast.dart';
import '../core/di/injection.dart';
import '../core/grpc/auth_interceptor.dart';
import '../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../core/theme/app_theme.dart';
import '../core/utils/image_sizing.dart';
import '../core/utils/media_type.dart';
import '../features/audio/presentation/audio_home.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_event.dart';
import '../features/auth/friendly_error.dart';
import '../features/media/active_plugin_controller.dart';
import '../features/media/bloc/continue_watching_bloc.dart';
import '../features/media/bloc/continue_watching_event.dart';
import '../features/media/bloc/continue_watching_state.dart';
import '../features/media/bloc/discovery_bloc.dart';
import '../features/media/bloc/discovery_event.dart';
import '../features/media/presentation/live_rows_refresher.dart';
import '../features/media/bloc/discovery_state.dart';
import '../features/media/catalog_ranking.dart';
import '../features/media/paging.dart';
import '../shared/widgets/more_items_tile.dart';
import '../shared/widgets/card_badge.dart';
import '../shared/widgets/rank_number.dart';
import '../features/media/bloc/plugin_bloc.dart';
import '../features/media/bloc/plugin_event.dart';
import '../features/media/bloc/plugin_state.dart';
import '../features/media/data/continue_watching_item.dart';
import '../features/media/data/media_repository.dart';
import '../features/media/new_episodes.dart';
import '../features/media/plugin_kinds.dart';
import '../features/player/continue_watching_launch.dart';
import '../features/player/episode_poster.dart' show episodeBadge;
import '../features/player/resolve_and_play.dart' show PlayerLaunchGuard;
import '../features/player/stream_warmer.dart';
import 'widgets/kind_selector.dart';
import 'widgets/mobile_hero.dart';
import 'widgets/mobile_poster_card.dart';
import 'widgets/plugin_switcher_pill.dart';
import 'widgets/press_scale.dart';
import 'widgets/staggered_card.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
import '../shared/responsive.dart' show captionBoxHeight;
import '../shared/utils/tap_guard.dart';
import '../features/media/my_list.dart';
import '../features/media/no_plugins.dart';

class MobileHomeScreen extends StatelessWidget {
  /// Whether this tab is the one on screen (the shell keeps every tab alive
  /// in an `IndexedStack`): a hidden home must not poll its live rows.
  final bool visible;

  const MobileHomeScreen({super.key, this.visible = true});

  @override
  Widget build(BuildContext context) {
    final pluginBloc = getIt<PluginBloc>();
    if (pluginBloc.state is PluginInitial) {
      pluginBloc.add(const LoadPluginsEvent());
    }
    final cwBloc = getIt<ContinueWatchingBloc>();
    if (cwBloc.state is ContinueWatchingInitial) {
      cwBloc.add(const LoadContinueWatchingEvent());
    }
    return MultiBlocProvider(
      providers: [
        BlocProvider.value(value: pluginBloc),
        BlocProvider.value(value: cwBloc),
      ],
      child: _MobileHomeView(visible: visible),
    );
  }
}

class _MobileHomeView extends StatefulWidget {
  final bool visible;

  const _MobileHomeView({this.visible = true});

  @override
  State<_MobileHomeView> createState() => _MobileHomeViewState();
}

class _MobileHomeViewState extends State<_MobileHomeView> {
  // Shared with MobileSearchScreen (see the class doc) — replaces a local
  // `_activeId` field that only this screen ever saw.
  final _activePlugin = getIt<ActivePluginController>();

  // Continue-watching auto-refresh on return from the player — mirrors
  // _HomeViewState._onNav on TV (home_view.dart). Without this, the home
  // (kept alive in mobile_shell's IndexedStack) never re-loads the CW row
  // after watching something: it only reloads once, in build() above, and
  // the only other trigger is the user's own pull-to-refresh.
  bool _playerWasActive = false;
  Timer? _cwReloadTimer;
  Timer? _cwReloadTimer2;
  GoRouter? _router;

  @override
  void initState() {
    super.initState();
    _activePlugin.addListener(_onActiveChanged);
    MyList.instance.refresh();
  }

  void _onActiveChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final router = GoRouter.of(context);
    if (_router != router) {
      _router?.routerDelegate.removeListener(_onNav);
      _router = router;
      router.routerDelegate.addListener(_onNav);
    }
  }

  void _onNav() {
    if (!mounted || _router == null) return;
    final path = _router!.routeInformationProvider.value.uri.path;
    if (path.startsWith('/player')) {
      _playerWasActive = true;
    } else if (_playerWasActive) {
      _playerWasActive = false;
      final bloc = getIt<ContinueWatchingBloc>();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) bloc.add(const LoadContinueWatchingEvent());
      });
      // Retry after the player's fire-and-forget dispose-time save has had
      // time to reach mycelium and commit (same reasoning as TV's
      // home_view.dart:_onNav).
      _cwReloadTimer?.cancel();
      _cwReloadTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) bloc.add(const LoadContinueWatchingEvent());
      });
      // Safety net for a slow/loaded server where even the 1.5s retry above
      // loses the race against the player's fire-and-forget save.
      _cwReloadTimer2?.cancel();
      _cwReloadTimer2 = Timer(const Duration(milliseconds: 4000), () {
        if (mounted) bloc.add(const LoadContinueWatchingEvent());
      });
    }
  }

  @override
  void dispose() {
    _cwReloadTimer?.cancel();
    _cwReloadTimer2?.cancel();
    _router?.routerDelegate.removeListener(_onNav);
    _activePlugin.removeListener(_onActiveChanged);
    super.dispose();
  }

  List<PluginInfo> _pluginsOf(PluginState s) =>
      s is PluginsLoaded ? s.plugins : const [];

  /// Resolves the active plugin by identity, same as the pre-shared-state
  /// version — and re-seeds the shared controller (post-frame, not during
  /// build) whenever its current value doesn't match a real plugin: unset
  /// on first load, or pointing at one that's since vanished server-side.
  PluginInfo? _active(List<PluginInfo> plugins) {
    if (plugins.isEmpty) return null;
    final id = _activePlugin.value;
    PluginInfo? match;
    for (final p in plugins) {
      if (p.pluginId == id) match = p;
    }
    final kind = _savedKind;
    final found = match ??
        plugins.firstWhere((p) => p.isReady && PluginKinds.of(p) == kind,
            orElse: () => plugins.firstWhere((p) => p.isReady,
                orElse: () => plugins.first));
    if (found.pluginId != id) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _activePlugin.value = found.pluginId;
      });
    }
    return found;
  }

  // Video / Musica / Podcast: the last one chosen by this profile is where
  // the home opens next time.
  static String get _kindKey =>
      'home_kind:${getIt<AuthInterceptor>().profileId ?? ''}';
  static MediaKind get _savedKind =>
      MediaKind.values
          .asNameMap()[getIt<SharedPreferences>().getString(_kindKey)] ??
      MediaKind.standard;

  // The plugin last shown for each kind, to come back to it.
  final _lastOfKind = <MediaKind, String>{};

  void _select(List<PluginInfo> plugins, String id) {
    final p = plugins.firstWhere((p) => p.pluginId == id);
    final kind = PluginKinds.of(p);
    _lastOfKind[kind] = id;
    getIt<SharedPreferences>().setString(_kindKey, kind.name);
    _activePlugin.value = id;
  }

  void _selectKind(List<PluginInfo> plugins, MediaKind kind) {
    final of = plugins.where((p) => PluginKinds.of(p) == kind).toList();
    if (of.isEmpty) return;
    final last = _lastOfKind[kind];
    _select(
        plugins,
        of.any((p) => p.pluginId == last)
            ? last!
            : of.firstWhere((p) => p.isReady, orElse: () => of.first).pluginId);
  }

  void _profileSheet() {
    if (!TapGuard.acquire()) return; // double tap — see tap_guard.dart
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.people_alt_outlined,
                  color: AppTheme.textMid),
              title: const Text('Cambia profilo',
                  style: TextStyle(color: AppTheme.textHigh)),
              onTap: () {
                if (!popIfCurrent(ctx)) return;
                getIt<AuthBloc>().add(const SwitchProfileEvent());
              },
            ),
            ListTile(
              leading: const Icon(Icons.logout, color: Color(0xFFFF6B6B)),
              title: const Text('Esci',
                  style: TextStyle(color: Color(0xFFFF6B6B))),
              onTap: () {
                if (!popIfCurrent(ctx)) return;
                getIt<AuthBloc>().add(const LogoutEvent());
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _noPlugins() {
    final text = NoPluginsText.current();
    return _ErrorBody(
      icon: Icons.extension_off_rounded,
      message: '${text.title}.\n${text.message}',
      onRetry: text.allHidden
          ? null
          : () => context.read<PluginBloc>().add(const LoadPluginsEvent()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<PluginBloc, PluginState>(
      builder: (context, state) {
        final plugins = _pluginsOf(state);
        final active = _active(plugins);

        final Widget body = switch (state) {
          PluginLoading() ||
          PluginInitial() =>
            const Center(child: CircularProgressIndicator()),
          PluginError(:final message, :final certMismatch) => _ErrorBody(
              // certMismatch: see grpc_errors.dart:looksLikeCertificateMismatch
              // — the server IS reachable, the pinned TLS fingerprint just no
              // longer matches (e.g. mycelium reinstalled/reset).
              message: certMismatch
                  ? 'Il certificato del server è cambiato — probabilmente è '
                      'stato reinstallato o resettato. Ripeti la ricerca per '
                      'abbinarlo di nuovo.'
                  : message,
              onRetry: () =>
                  context.read<PluginBloc>().add(const LoadPluginsEvent()),
              onSecondary: certMismatch
                  ? () => getIt<AuthBloc>().add(const ChangeServerEvent())
                  : null,
              secondaryLabel: certMismatch ? 'Ripeti ricerca' : null,
            ),
          _ when plugins.isEmpty => _noPlugins(),
          _ when active != null => _PluginContent(
              key: ValueKey(active.pluginId),
              plugin: active,
              visible: widget.visible,
            ),
          _ => const SizedBox.shrink(),
        };

        // A plain Column, not a Stack: the bar owns real layout height, so
        // nothing (hero backdrop, a hero-less live plugin's first row) ever
        // renders behind the wordmark or the plugin pills.
        return Column(
          children: [
            _HomeTopBar(
              plugins: plugins,
              active: active,
              onSelect: (id) => _select(plugins, id),
              onKind: (kind) {
                if (active != null) {
                  _lastOfKind[PluginKinds.of(active)] = active.pluginId;
                }
                _selectKind(plugins, kind);
              },
              onProfile: _profileSheet,
            ),
            Expanded(child: body),
          ],
        );
      },
    );
  }
}

/// Room the top bar's ends take, on each side of the centred pill: the
/// remote and profile buttons (2 × 48) plus the bar's 8 px right padding.
const double _topBarSideClearance = 104;

/// Opaque top bar: wordmark + profile button + the active-plugin switcher
/// pill, sitting above the scrolling content (never over it).
class _HomeTopBar extends StatelessWidget {
  final List<PluginInfo> plugins;
  final PluginInfo? active;
  final ValueChanged<String> onSelect;
  final ValueChanged<MediaKind> onKind;
  final VoidCallback onProfile;

  const _HomeTopBar({
    required this.plugins,
    required this.active,
    required this.onSelect,
    required this.onKind,
    required this.onProfile,
  });

  @override
  Widget build(BuildContext context) {
    final kinds = {for (final p in plugins) PluginKinds.of(p)};
    final kind = active == null ? null : PluginKinds.of(active!);
    return Material(
      color: AppTheme.bg,
      child: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // The pill is centred on the screen, not in the room left
                // between the wordmark and the buttons: the remote button
                // made the right side wider and pushed it off centre. It
                // keeps the same clearance on both sides (the buttons'
                // width), shrinking its label if it must.
                Stack(
                  alignment: Alignment.center,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                      child: Row(
                        children: [
                          SvgPicture.asset(
                            'assets/branding/pileus_wordmark.svg',
                            height: 26,
                            colorFilter: const ColorFilter.mode(
                                AppTheme.textHigh, BlendMode.srcIn),
                          ),
                          const Spacer(),
                          // Telecomando: drives a Pileus TV on the same
                          // mycelium (remote_control_screen.dart).
                          // Lit while a TV is where playback goes
                          // (remote_cast.dart).
                          ValueListenableBuilder<RemoteTarget?>(
                            valueListenable: RemoteCast.instance.target,
                            builder: (_, cast, __) => IconButton(
                              onPressed: () => context.push('/remote'),
                              tooltip: cast == null
                                  ? 'Telecomando'
                                  : 'Telecomando · ${cast.label}',
                              icon: Icon(
                                  cast == null
                                      ? Icons.settings_remote_rounded
                                      : Icons.cast_connected_rounded,
                                  color: cast == null
                                      ? AppTheme.textMid
                                      : AppTheme.primary),
                            ),
                          ),
                          IconButton(
                            onPressed: onProfile,
                            tooltip: 'Profilo',
                            icon: const CircleAvatar(
                              radius: 15,
                              backgroundColor: AppTheme.surface,
                              child: Icon(Icons.person_rounded,
                                  size: 18, color: AppTheme.textMid),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: _topBarSideClearance),
                      child: PluginSwitcherPill(
                        // With the kinds below, the pill only switches
                        // within the one shown.
                        plugins: kinds.length > 1
                            ? [
                                for (final p in plugins)
                                  if (PluginKinds.of(p) == kind) p
                              ]
                            : plugins,
                        active: active,
                        onSelect: onSelect,
                      ),
                    ),
                  ],
                ),
                if (kinds.length > 1)
                  KindSelector(plugins: {
                    for (final k in kinds)
                      k: [
                        for (final p in plugins)
                          if (PluginKinds.of(p) == k) p.pluginId
                      ]
                  }, active: kind, onSelect: onKind),
              ],
            ),
          ),
          const Divider(height: 1, thickness: 1, color: AppTheme.border),
        ],
      ),
    );
  }
}

/// How far beyond the screen the home keeps its rows built: three or four of
/// them, against the one of Flutter's 250 px. Most of a row's cost (cards,
/// pictures to fetch and decode) is then paid while the page is still, not
/// in the middle of a scroll, and going back a little finds rows in place.
const double _rowsAhead = 1000;

class _PluginContent extends StatefulWidget {
  final PluginInfo plugin;
  final bool visible;
  const _PluginContent({super.key, required this.plugin, this.visible = true});

  @override
  State<_PluginContent> createState() => _PluginContentState();
}

class _PluginContentState extends State<_PluginContent> {
  final _blocs = <String, DiscoveryBloc>{};

  List<CatalogDef> get _catalogs => widget.plugin.catalogs;

  CatalogDef? get _heroCatalog {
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
  void didUpdateWidget(_PluginContent old) {
    super.didUpdateWidget(old);
    if (old.plugin != widget.plugin) _liveRefresher.watch(_catalogs);
    _liveRefresher.setVisible(widget.visible);
    // Same plugin id (the parent keys us by it) but its catalog set can
    // still change — a plugin that becomes ready gains catalogs, or the
    // admin edits them. Reconcile: close blocs for gone catalogs, spawn
    // blocs for new ones. Without this, build's `_blocs[c.id]!` throws.
    _syncBlocs();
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
    context.read<PluginBloc>().add(const RefreshPluginsEvent(force: true));
    context.read<ContinueWatchingBloc>().add(const LoadContinueWatchingEvent());
    for (final c in _catalogs) {
      _blocs[c.id]?.add(LoadCatalogEvent(
        pluginId: widget.plugin.pluginId,
        catalogId: c.id,
        cacheTtlSeconds: c.cacheTtlSeconds,
        forceRefresh: true,
      ));
    }
    await Future.delayed(const Duration(milliseconds: 400));
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.plugin;

    // Not-ready plugin (needsConfig / syncing / error / no catalogs) — the
    // mobile parallel to the TV _PluginNotReadyPage. Without this the home
    // just shows the top bar over an empty list.
    final ({IconData icon, String title, String sub})? notReady = p.needsConfig
        ? (
            icon: Icons.settings_outlined,
            title: 'Configurazione richiesta',
            sub: 'Configura ${p.name} dal pannello admin.'
          )
        : p.statusLabel == 'syncing'
            ? (
                icon: Icons.sync_rounded,
                title: 'Sincronizzazione in corso…',
                sub: p.statusDetail.isNotEmpty
                    ? p.statusDetail
                    : '${p.name} sta sincronizzando i contenuti.'
              )
            : p.statusLabel == 'error'
                ? (
                    icon: Icons.error_outline_rounded,
                    title: 'Errore plugin',
                    sub: p.statusDetail.isNotEmpty
                        ? p.statusDetail
                        : '${p.name} ha segnalato un errore.'
                  )
                : _catalogs.isEmpty
                    ? (
                        icon: Icons.inbox_outlined,
                        title: 'Nessun contenuto',
                        sub: 'Questo plugin non espone cataloghi.'
                      )
                    : null;

    if (notReady != null) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          children: [
            SizedBox(height: MediaQuery.sizeOf(context).height * 0.28),
            Icon(notReady.icon, size: 48, color: AppTheme.textLow),
            const SizedBox(height: 16),
            Text(notReady.title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 17,
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 40),
              child: Text(notReady.sub,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppTheme.textMid)),
            ),
          ],
        ),
      );
    }

    if (PluginKinds.of(p) != MediaKind.standard) {
      return AudioHome(plugin: p, blocs: _blocs, onRefresh: _refresh);
    }

    final hero = _heroCatalog;

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 28),
        scrollCacheExtent: const ScrollCacheExtent.pixels(_rowsAhead),
        children: [
          if (hero != null)
            BlocBuilder<DiscoveryBloc, DiscoveryState>(
              bloc: _blocs[hero.id],
              builder: (context, s) {
                if (s is DiscoveryLoaded && s.items.isNotEmpty) {
                  return MobileHero(
                    pluginId: widget.plugin.pluginId,
                    item: s.items.first,
                  );
                }
                // Nothing to feature: its row below says why (or, empty,
                // isn't there). The box is only for a load on its way.
                if (s is DiscoveryError || s is DiscoveryLoaded) {
                  return const SizedBox.shrink();
                }
                return SizedBox(
                  height: (MediaQuery.sizeOf(context).height * 0.56)
                      .clamp(420.0, 560.0),
                  child: const ColoredBox(color: AppTheme.surface),
                );
              },
            ),
          _CwRail(pluginId: widget.plugin.pluginId),
          for (final c in _catalogs)
            _CatalogRow(
              pluginId: widget.plugin.pluginId,
              def: c,
              bloc: _blocs[c.id]!,
              skipFirst: c.id == hero?.id,
            ),
        ],
      ),
    );
  }
}

class _CatalogRow extends StatelessWidget {
  final String pluginId;
  final CatalogDef def;
  final DiscoveryBloc bloc;
  final bool skipFirst;

  const _CatalogRow({
    required this.pluginId,
    required this.def,
    required this.bloc,
    required this.skipFirst,
  });

  @override
  Widget build(BuildContext context) {
    final landscape = def.cardLayout == 'landscape' || def.type == 'live';
    final cardW = landscape ? 240.0 : 124.0;
    final imgH = landscape ? cardW * 9 / 16 : cardW * 3 / 2;
    // The card's caption is two lines at fontSize 13 plus a 6 px gap: 44 px
    // covers it at 100%, but with the system text enlarged the title runs
    // out of the row (RenderFlex overflow), so the reserve follows the
    // scale instead of staying fixed.
    final caption = captionBoxHeight(context, 13);
    final rowH = imgH + (caption > 44.0 ? caption : 44.0);
    // A Top 10: the first kRankedMaxItems, each beside its number, no more
    // pages — and its #1 stays even when the hero shows it too.
    final ranked = isRankedCatalog(def);
    final slotW = ranked ? rankedSlotWidth(cardW) : cardW;

    return BlocBuilder<DiscoveryBloc, DiscoveryState>(
      bloc: bloc,
      builder: (context, s) {
        Widget body;
        if (s is DiscoveryLoaded) {
          var items = s.items;
          // Drop the item promoted to the hero — even when it's the only one
          // in this catalog (else it shows both as hero and as a lone card).
          if (ranked) {
            items = items.take(kRankedMaxItems).toList();
          } else if (skipFirst && items.isNotEmpty) {
            items = items.sublist(1);
          }
          if (items.isEmpty) return const SizedBox.shrink();
          // Further pages load by themselves as the row is scrolled (the
          // list builds cards just before they show), up to kHomeRowMaxItems.
          final more = !ranked && showsMoreSlot(s, cap: kHomeRowMaxItems);
          body = ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length + (more ? 1 : 0),
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) {
              if (!ranked &&
                  nearEnd(i, items.length) &&
                  canAutoLoadMore(s, cap: kHomeRowMaxItems)) {
                bloc.add(LoadMoreCatalogEvent(
                    pluginId: pluginId, catalogId: def.id));
              }
              if (i >= items.length) {
                return MoreItemsTile(
                  width: cardW,
                  landscape: landscape,
                  failed: s.loadMoreFailed,
                  onRetry: () => bloc.add(LoadMoreCatalogEvent(
                      pluginId: pluginId, catalogId: def.id)),
                );
              }
              final card = MobilePosterCard(
                pluginId: pluginId,
                item: items[i],
                width: cardW,
                landscape: landscape,
              );
              return StaggeredCard(
                width: slotW,
                imageWidth: cardW,
                imageHeight: imgH,
                child: ranked
                    ? RankedCardSlot(
                        rank: rankFor(catalogItemRank(items[i]), i),
                        cardWidth: cardW,
                        cardHeight: imgH,
                        card: card)
                    : card,
              );
            },
          );
        } else if (s is DiscoveryError) {
          // A failed load used to render nothing at all: the row vanished
          // with no message and no way back. Nothing else brings it back
          // either — LiveRowsRefresher and the logo retry only send
          // RefreshCatalogEvent, which _onRefreshCatalog drops unless the
          // state is already DiscoveryLoaded — so only the user's own
          // pull-to-refresh ever recovered it.
          body = _RowErrorBody(
            message: friendlyOperationErrorMessage(s.errorCode),
            onRetry: () => bloc.add(LoadCatalogEvent(
              pluginId: pluginId,
              catalogId: def.id,
              cacheTtlSeconds: def.cacheTtlSeconds,
            )),
          );
        } else {
          body = ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: 4,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, __) => Container(
              width: cardW,
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.only(top: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  def.name,
                  style: const TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              SizedBox(height: rowH, child: body),
            ],
          ),
        );
      },
    );
  }
}

/// Body of a catalog row whose load failed: what went wrong plus the only
/// action that recovers it (a fresh LoadCatalogEvent — a RefreshCatalogEvent
/// would be dropped, see _CatalogRow's DiscoveryError branch).
class _RowErrorBody extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _RowErrorBody({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded,
              color: AppTheme.textLow, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppTheme.textMid, fontSize: 13),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('Riprova')),
        ],
      ),
    );
  }
}

class _CwRail extends StatelessWidget {
  final String pluginId;
  const _CwRail({required this.pluginId});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ContinueWatchingBloc, ContinueWatchingState>(
      builder: (context, s) {
        if (s is! ContinueWatchingLoaded) return const SizedBox.shrink();
        // Only this plugin's own resume entries — a title from another
        // plugin belongs on that plugin's home, not here.
        final items = s.items.where((i) => i.providerID == pluginId).toList();
        if (items.isEmpty) return const SizedBox.shrink();
        // Caption of _CwCard: the 6 px gap plus its two lines (series
        // overline at 11, title at 13), scaled like the rest of the app.
        final captionReserve = captionBoxHeight(context, 11, lines: 1) +
            captionBoxHeight(context, 13, lines: 1);
        return Padding(
          padding: const EdgeInsets.only(top: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  'Continua a guardare',
                  style: TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              SizedBox(
                // +14 over the old constant: room for the series-name
                // overline the card can now show above the episode title.
                // A fixed reserve only covers it at 100%: with the system
                // text enlarged the overline + title no longer fit inside
                // the box (RenderFlex overflowed on the bottom), so — as
                // _CatalogRow does on the same home — the reserve follows
                // the text scale.
                height:
                    240 * 9 / 16 + (captionReserve > 58 ? captionReserve : 58),
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (_, i) => _CwCard(item: items[i]),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CwCard extends StatelessWidget {
  final ContinueWatchingItem item;
  const _CwCard({required this.item});

  void _resume(BuildContext context) => PlayerLaunchGuard.push(
        GoRouter.of(context),
        '/player/${item.providerID}/${Uri.encodeComponent(item.playableID)}',
        extra: continueWatchingPlayerExtra(item),
      );

  void _sheet(BuildContext context) {
    if (!TapGuard.acquire()) return; // double tap — see tap_guard.dart
    final cwBloc = context.read<ContinueWatchingBloc>();
    // The sheet open is a "maybe resume": warm the exact stream "Riprendi"
    // resumes (playableID, see continueWatchingPlayerExtra). Closing it
    // before the delay cancels.
    final warm = getIt<StreamWarmer>()
        .schedule(item.providerID, () async => item.playableID);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                item.showTitle.isNotEmpty ? item.showTitle : item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 16,
                    fontWeight: FontWeight.w700),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.play_arrow_rounded,
                  color: AppTheme.textHigh),
              title: const Text('Riprendi',
                  style: TextStyle(color: AppTheme.textHigh)),
              onTap: () {
                if (!popIfCurrent(sheetCtx)) return;
                _resume(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline_rounded,
                  color: AppTheme.textMid),
              title: const Text('Dettagli',
                  style: TextStyle(color: AppTheme.textHigh)),
              onTap: () {
                if (!popIfCurrent(sheetCtx)) return;
                // For an episode, parentID is the season/show directory —
                // that's what getDetails resolves to the series page (with
                // its season picker). Movies have no parent → the item id.
                final target =
                    item.parentID.isNotEmpty ? item.parentID : item.playableID;
                context.pushGuarded(
                    '/details/${item.providerID}/${Uri.encodeComponent(target)}');
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.delete_outline, color: Color(0xFFFF6B6B)),
              title: const Text('Rimuovi da Continua a guardare',
                  style: TextStyle(color: Color(0xFFFF6B6B))),
              // Waits for the repository's answer: a refusal (session over,
              // profile locked) puts the card back, so confirming "removed"
              // there would be a lie.
              onTap: () async {
                if (!popIfCurrent(sheetCtx)) return;
                final outcome = Completer<bool>();
                cwBloc.add(RemoveContinueWatchingEvent(
                    item.providerID, item.playableID,
                    outcome: outcome));
                final ok = await outcome.future;
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(ok
                      ? 'Rimosso da Continua a guardare'
                      : 'Rimozione non riuscita'),
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 2),
                ));
              },
            ),
          ],
        ),
      ),
    ).whenComplete(warm.cancel);
  }

  @override
  Widget build(BuildContext context) {
    const w = 240.0;
    final imgW = cacheWidthFor(context, w);
    return SizedBox(
      width: w,
      child: PressScale(
        onTap: () => _resume(context),
        onLongPress: () => _sheet(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                children: [
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: item.poster.isNotEmpty
                        ? CachedNetworkImage(
                            // Web-only, no-op on every other platform — see image_sizing.dart's
                            // "ImageRenderMethodForWeb.HttpGet" section for why every
                            // CachedNetworkImage call site in the app sets this.
                            imageRenderMethodForWeb:
                                ImageRenderMethodForWeb.HttpGet,
                            imageUrl: posterSrc(item.poster, imgW, proxy: true),
                            memCacheWidth: imgW,
                            fit: BoxFit.cover,
                            fadeInDuration: motionDuration(
                                const Duration(milliseconds: 180)),
                            // Not the package's 1 s: the flat placeholder would stay a
                            // second animated layer under every poster that lands.
                            fadeOutDuration: Duration.zero,
                            placeholder: (_, __) =>
                                const ColoredBox(color: AppTheme.surface2),
                            errorWidget: (_, __, ___) =>
                                const ColoredBox(color: AppTheme.surface2),
                          )
                        : const ColoredBox(color: AppTheme.surface2),
                  ),
                  if (item.progressFraction > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: item.progressFraction,
                        minHeight: 3,
                        backgroundColor: Colors.black45,
                        color: AppTheme.primary,
                      ),
                    ),
                  const Positioned.fill(
                    child: Center(
                      child: Icon(Icons.play_circle_fill_rounded,
                          color: Colors.white70, size: 40),
                    ),
                  ),
                  ...cardBadgeOverlay(item.badge, top: true, fontSize: 10),
                ],
              ),
            ),
            const SizedBox(height: 6),
            // Series name (overline) + what's actually playing (episode/movie
            // title) — was collapsed to just the series name before, which
            // silently dropped the episode number/name entirely. Matches the
            // TV card's overline+title convention. "S{x} · E{y}" rides on
            // the same line when known — see episode_poster.dart's
            // episodeBadge().
            Builder(builder: (_) {
              final showOverline = item.showTitle.isNotEmpty &&
                  item.showTitle.toLowerCase() != item.title.toLowerCase();
              final badge = episodeBadge(item.seasonNumber, item.episodeNumber,
                  numbering: item.episodeNumbering);
              if (!showOverline && badge.isEmpty) {
                return const SizedBox.shrink();
              }
              final text = showOverline
                  ? (badge.isEmpty
                      ? item.showTitle
                      : '${item.showTitle} · $badge')
                  : badge;
              return Text(
                text,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppTheme.textLow, fontSize: 11),
              );
            }),
            Text(
              item.title,
              maxLines: 1,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppTheme.textMid, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBody extends StatelessWidget {
  final IconData icon;
  final String message;
  final VoidCallback? onRetry;
  final VoidCallback? onSecondary;
  final String? secondaryLabel;
  const _ErrorBody({
    this.icon = Icons.cloud_off_rounded,
    required this.message,
    this.onRetry,
    this.onSecondary,
    this.secondaryLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: AppTheme.textLow, size: 44),
            const SizedBox(height: 14),
            Text(message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.textMid)),
            if (onRetry != null || onSecondary != null) ...[
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                children: [
                  if (onRetry != null)
                    FilledButton(
                        onPressed: onRetry, child: const Text('Riprova')),
                  if (onSecondary != null && secondaryLabel != null)
                    OutlinedButton(
                        onPressed: onSecondary, child: Text(secondaryLabel!)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
