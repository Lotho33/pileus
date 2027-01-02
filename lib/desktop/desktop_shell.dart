import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/di/injection.dart';
import '../core/grpc/auth_interceptor.dart';
import '../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../core/theme/app_theme.dart';
import '../core/update/update_prompt.dart';
import '../core/utils/media_type.dart';
import '../core/utils/metrics.dart';
import '../shared/widgets/offline_banner.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_event.dart';
import '../features/media/bloc/continue_watching_bloc.dart';
import '../features/media/bloc/continue_watching_event.dart';
import '../features/media/bloc/continue_watching_state.dart';
import '../features/media/bloc/plugin_bloc.dart';
import '../features/media/bloc/plugin_event.dart';
import '../features/media/bloc/plugin_state.dart';
import '../shared/responsive.dart';
import 'desktop_home_screen.dart';
import 'desktop_search_screen.dart';
import 'desktop_my_list_pane.dart';
import 'desktop_settings_pane.dart';
import 'widgets/desktop_nav_rail.dart';
import '../features/downloads/presentation/downloads_page.dart';
import '../features/media/my_list.dart';
import '../features/media/no_plugins.dart';
import '../features/media/plugin_kinds.dart';
import '../features/media/presentation/calendar_screen.dart';
import '../features/remote/remote_control_screen.dart';
import 'audio/desktop_audio_frame.dart';
import 'widgets/desktop_dialogs.dart';
import 'widgets/desktop_narrow_page.dart';
import 'widgets/desktop_plugin_column.dart';
import 'widgets/desktop_top_bar.dart';

/// The desktop home destination: the top bar over a content area that swaps
/// between its panes, the home with its plugins beside it. Details / player
/// push as full-screen routes on top; the audio pages open over the panes,
/// under the bar.
class DesktopShell extends StatefulWidget {
  /// false: the web page on a computer, still with the plugin rail and the
  /// film rows for everything.
  final bool app;
  const DesktopShell({super.key, this.app = true});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  DesktopSection _section = DesktopSection.home;
  // Download and Calendario are built when first opened (no request at
  // start-up) and reload each time they're picked again.
  final Map<DesktopSection, int> _visits = {};

  void _select(DesktopSection s) {
    _closeAudioPages();
    setState(() {
      if (s == DesktopSection.downloads ||
          s == DesktopSection.calendar ||
          s == DesktopSection.search) {
        _visits[s] = (_visits[s] ?? 0) + 1;
      }
      _section = s;
    });
  }

  // ── the audio pages over the panes ─────────────────────────────────────
  // How many are open: one at least, and the panes below are at rest.
  int _audioPages = 0;
  late final _audioObserver = _Depth((n) {
    // Told while the navigator is building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _audioPages = n);
    });
  });

  void _closeAudioPages() => DesktopAudioUi.instance.pages.currentState
      ?.popUntil((route) => route.isFirst);

  // ── the app's frame ────────────────────────────────────────────────────
  /// The plugins lie at the left of the home only: its pane leaves them room,
  /// on screen or not, or each change of page would lay the home out again.
  double _columnInset(List<PluginInfo> of, bool labels) => of.length < 2
      ? 0
      : DesktopPluginColumn.left +
          DesktopPluginColumn.width(labels: labels) +
          24 -
          DesktopTopBar.edge; // the page's own

  Widget _appFrame(
      List<PluginInfo> plugins, PluginInfo? active, Widget content) {
    final of = _ofKind(plugins, active);
    return Column(children: [
      DesktopTopBar(
        section: _section,
        onSection: _select,
        plugins: plugins,
        active: active,
        onKind: (k) => _selectKind(plugins, k),
        onProfile: _profileMenu,
      ),
      Expanded(
        child: Padding(
          padding: EdgeInsets.only(right: DesktopPanelInset.of(context)),
          child: Stack(children: [
            // On its own, or an audio page would hide the top bar too.
            Positioned.fill(
                child: Semantics(
                    container: true, explicitChildNodes: true, child: content)),
            if (_section == DesktopSection.home && of.length > 1)
              Positioned(
                left: DesktopPluginColumn.left,
                top: 0,
                bottom: 0,
                child: DesktopPluginColumn(
                  labels: _labels(context),
                  onLabels: _roomy(context) ? _setLabels : null,
                  plugins: of,
                  activePluginId: active?.pluginId,
                  onPlugin: (id) => _selectPlugin(plugins, id),
                ),
              ),
          ]),
        ),
      ),
    ]);
  }

  /// The audio pages, over the panes.
  Widget _audioLayer(bool covered, double left) => Positioned.fill(
        left: left,
        child: IgnorePointer(
          ignoring: !covered,
          // Any page hides what is under it from a screen reader: the empty
          // one always there hid the whole app.
          child: ExcludeSemantics(
            excluding: !covered,
            child: Navigator(
              key: DesktopAudioUi.instance.pages,
              observers: [_audioObserver],
              onGenerateRoute: (_) => PageRouteBuilder<void>(
                  opaque: false,
                  pageBuilder: (_, __, ___) => const SizedBox.shrink()),
            ),
          ),
        ),
      );

  /// The plugins' names have room, beside their icons.
  static bool _roomy(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 1000;

  // Of this computer, whoever uses it.
  static const _iconsKey = 'desktop_plugin_icons_only';
  late bool _iconsOnly = getIt<SharedPreferences>().getBool(_iconsKey) ?? false;

  bool _labels(BuildContext context) => _roomy(context) && !_iconsOnly;

  void _setLabels(bool on) {
    setState(() => _iconsOnly = !on);
    getIt<SharedPreferences>().setBool(_iconsKey, !on);
  }

  List<PluginInfo> _ofKind(List<PluginInfo> plugins, PluginInfo? active) => [
        if (active != null)
          for (final p in plugins)
            if (PluginKinds.of(p) == PluginKinds.of(active)) p
      ];

  // ── Video / Musica / Podcast ───────────────────────────────────────────
  // The last one chosen by this profile is where the app opens next time (as
  // on the phone), and each goes back to the plugin last shown in it.
  static String get _kindKey =>
      'home_kind:${getIt<AuthInterceptor>().profileId ?? ''}';
  final _lastOfKind = <MediaKind, String>{};

  void _selectPlugin(List<PluginInfo> plugins, String id) {
    _closeAudioPages();
    for (final p in plugins) {
      if (p.pluginId != id) continue;
      final kind = PluginKinds.of(p);
      _lastOfKind[kind] = id;
      getIt<SharedPreferences>().setString(_kindKey, kind.name);
    }
    setState(() {
      _activePluginId = id;
      _section = DesktopSection.home;
    });
  }

  void _selectKind(List<PluginInfo> plugins, MediaKind kind) {
    final of = [
      for (final p in plugins)
        if (PluginKinds.of(p) == kind) p
    ];
    if (of.isEmpty) return _select(DesktopSection.home);
    final last = _lastOfKind[kind];
    _selectPlugin(
        plugins,
        of.any((p) => p.pluginId == last)
            ? last!
            : of.firstWhere((p) => p.isReady, orElse: () => of.first).pluginId);
  }

  Widget _lazyPane(DesktopSection s, Widget Function() build) {
    final n = _visits[s] ?? 0;
    return n == 0
        ? const SizedBox.shrink()
        : KeyedSubtree(key: ValueKey('$s#$n'), child: build());
  }

  String? _activePluginId;
  bool _railExtended = true;

  // Continue-watching auto-refresh on return from the player — mirrors
  // _HomeViewState._onNav on TV (home_screen/home_view.dart). DesktopShell
  // stays mounted under `/player` (pushed with context.push, see
  // desktop_home_screen.dart:_resume), so without this the CW row here only
  // ever loads once (below) and after an explicit pull-to-refresh.
  bool _playerWasActive = false;
  Timer? _cwReloadTimer;
  Timer? _cwReloadTimer2;
  GoRouter? _router;

  @override
  void initState() {
    super.initState();
    // Startup clock (Metrics.startup) ends on the home's first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => Metrics.homeShown());
    MyList.instance.refresh();
    final pb = getIt<PluginBloc>();
    if (pb.state is PluginInitial) pb.add(const LoadPluginsEvent());
    final cw = getIt<ContinueWatchingBloc>();
    if (cw.state is ContinueWatchingInitial) {
      cw.add(const LoadContinueWatchingEvent());
    }
    // "A newer release is out", as on the TV home, with its download.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybePromptForUpdate(context, download: true);
    });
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
    super.dispose();
  }

  List<PluginInfo> _pluginsOf(PluginState s) =>
      s is PluginsLoaded ? s.plugins : const [];

  PluginInfo? _active(List<PluginInfo> plugins) {
    if (plugins.isEmpty) return null;
    for (final p in plugins) {
      if (p.pluginId == _activePluginId) return p;
    }
    if (widget.app) {
      final kind = MediaKind.values
              .asNameMap()[getIt<SharedPreferences>().getString(_kindKey)] ??
          MediaKind.standard;
      for (final p in plugins) {
        if (p.isReady && PluginKinds.of(p) == kind) return p;
      }
    }
    return plugins.firstWhere((p) => p.isReady, orElse: () => plugins.first);
  }

  void _profileMenu() {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (ctx) => Dialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              ListTile(
                leading: const Icon(Icons.people_alt_outlined,
                    color: AppTheme.textMid),
                title: const Text('Cambia profilo',
                    style: TextStyle(color: AppTheme.textHigh)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  getIt<AuthBloc>().add(const SwitchProfileEvent());
                },
              ),
              ListTile(
                leading: const Icon(Icons.logout, color: Color(0xFFFF6B6B)),
                title: const Text('Esci',
                    style: TextStyle(color: Color(0xFFFF6B6B))),
                onTap: () {
                  Navigator.of(ctx).pop();
                  getIt<AuthBloc>().add(const LogoutEvent());
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider.value(value: getIt<PluginBloc>()),
        BlocProvider.value(value: getIt<ContinueWatchingBloc>()),
      ],
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        body: BlocBuilder<PluginBloc, PluginState>(
          builder: (context, ps) {
            final plugins = _pluginsOf(ps);
            final active = _active(plugins);

            return ResponsiveBuilder(
              builder: (context, bp, _) {
                // Auto-collapse the rail on smaller windows.
                final extended = _railExtended && bp.atLeastExpanded;
                final covered = _audioPages > 0;
                if (widget.app) {
                  final audio = covered ||
                      _section == DesktopSection.home &&
                          active != null &&
                          PluginKinds.of(active) != MediaKind.standard;
                  WidgetsBinding.instance.addPostFrameCallback(
                      (_) => DesktopAudioUi.instance.setInAudio(audio));
                }

                // Only the home of a kind with a choice of plugins.
                final inset = widget.app
                    ? _columnInset(_ofKind(plugins, active), _labels(context))
                    : 0.0;
                final content = Stack(
                  children: [
                    TickerMode(
                      enabled: !covered,
                      child: ExcludeSemantics(
                          excluding: covered,
                          child: RepaintBoundary(
                            child: IndexedStack(
                              index: _section.index,
                              children: [
                                // Every pane stays mounted here: the home's
                                // live-row poll has to be told when it stops
                                // being the one on screen.
                                Padding(
                                  padding: EdgeInsets.only(left: inset),
                                  child: _homePane(
                                      ps,
                                      active,
                                      _section == DesktopSection.home &&
                                          !covered),
                                ),
                                DesktopSearchScreen(
                                    app: widget.app,
                                    visible: _section == DesktopSection.search,
                                    visit: _visits[DesktopSection.search] ?? 0,
                                    homePluginId: active?.pluginId),
                                DesktopMyListPane(app: widget.app),
                                // IndexedStack keeps every child's State
                                // alive, so leaving this pane mounted would
                                // leave its DownloadsListCubit polling
                                // ListDownloads every 3 s for the rest of
                                // the session (it is rebuilt on every visit
                                // anyway — see _visits).
                                if (_section == DesktopSection.downloads)
                                  _lazyPane(
                                      DesktopSection.downloads,
                                      () => Padding(
                                          // With the page's own, the edge.
                                          padding: EdgeInsets.symmetric(
                                              horizontal: widget.app
                                                  ? DesktopTopBar.edge - 16
                                                  : 0),
                                          child: const DownloadsPage(
                                              embedded: true)))
                                else
                                  const SizedBox.shrink(),
                                _lazyPane(
                                    DesktopSection.calendar,
                                    () => CalendarScreen(
                                        embedded: true,
                                        margin: widget.app
                                            ? DesktopTopBar.edge
                                            : null,
                                        openLive: showDesktopLiveDialog)),
                                DesktopSettingsPane(app: widget.app),
                                // It asks the TV how it is all the time:
                                // only while it's the one on screen.
                                if (_section == DesktopSection.remote)
                                  const DesktopNarrowPage(
                                      child: RemoteControlScreen())
                                else
                                  const SizedBox.shrink(),
                              ],
                            ),
                          )),
                    ),
                    if (widget.app)
                      _audioLayer(
                          covered,
                          // Beside the plugins, not on the chosen one.
                          _section == DesktopSection.home && inset > 0
                              ? inset + DesktopTopBar.edge - 24
                              : 0),
                    const Positioned(
                        left: 0,
                        right: 0,
                        bottom: 20,
                        child: Center(child: OfflineBanner())),
                  ],
                );
                if (widget.app) return _appFrame(plugins, active, content);
                return Row(children: [
                  DesktopNavRail(
                    extended: extended,
                    labelSize: bp.railLabelSize,
                    onToggleExtended: () =>
                        setState(() => _railExtended = !_railExtended),
                    section: _section,
                    onSection: _select,
                    plugins: plugins,
                    activePluginId: active?.pluginId,
                    onPluginSelect: (id) => setState(() {
                      _activePluginId = id;
                      _section = DesktopSection.home;
                    }),
                    onProfile: _profileMenu,
                  ),
                  const VerticalDivider(width: 1, color: AppTheme.border),
                  Expanded(child: content),
                ]);
              },
            );
          },
        ),
      ),
    );
  }

  Widget _homePane(PluginState ps, PluginInfo? active, bool visible) {
    if (ps is PluginLoading || ps is PluginInitial) {
      return const Center(child: CircularProgressIndicator());
    }
    if (ps is PluginError) {
      // certMismatch: see grpc_errors.dart:looksLikeCertificateMismatch — the
      // server IS reachable, the pinned TLS fingerprint just no longer
      // matches (e.g. mycelium reinstalled/reset).
      return _ErrorPane(
        message: ps.certMismatch
            ? 'Il certificato del server è cambiato — probabilmente è stato '
                'reinstallato o resettato. Ripeti la ricerca per abbinarlo '
                'di nuovo.'
            : ps.message,
        onRetry: () => context.read<PluginBloc>().add(const LoadPluginsEvent()),
        onSecondary: ps.certMismatch
            ? () => getIt<AuthBloc>().add(const ChangeServerEvent())
            : null,
        secondaryLabel: ps.certMismatch ? 'Ripeti ricerca' : null,
      );
    }
    if (active == null) {
      final text = NoPluginsText.current();
      return _ErrorPane(
        icon: Icons.extension_off_rounded,
        message: '${text.title}.\n${text.message}',
        onRetry: text.allHidden
            ? null
            : () => context.read<PluginBloc>().add(const LoadPluginsEvent()),
      );
    }
    return DesktopHomeScreen(
        key: ValueKey(active.pluginId),
        plugin: active,
        visible: visible,
        app: widget.app);
  }
}

/// Counts the pages over a navigator's first one.
class _Depth extends NavigatorObserver {
  _Depth(this.onChange);
  final ValueChanged<int> onChange;
  int _n = -1; // the first one is pushed too

  void _add(Route<dynamic>? route, int by) {
    if (route is! PageRoute) return; // a menu over a page
    onChange(_n += by);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previous) =>
      _add(route, 1);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previous) =>
      _add(route, -1);
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previous) =>
      _add(route, -1);
}

class _ErrorPane extends StatelessWidget {
  final IconData icon;
  final String message;
  final VoidCallback? onRetry;
  final VoidCallback? onSecondary;
  final String? secondaryLabel;
  const _ErrorPane({
    this.icon = Icons.cloud_off_rounded,
    required this.message,
    this.onRetry,
    this.onSecondary,
    this.secondaryLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: AppTheme.textLow, size: 48),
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
    );
  }
}
