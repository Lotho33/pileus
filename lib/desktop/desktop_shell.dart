import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../core/di/injection.dart';
import '../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../core/theme/app_theme.dart';
import '../core/update/update_prompt.dart';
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
import '../features/media/presentation/calendar_screen.dart';
import 'widgets/desktop_dialogs.dart';

/// The desktop home destination: a left rail (Home / Cerca / plugin list /
/// Impostazioni) beside a content area that swaps between the three panes.
/// Details / player push as full-screen routes on top.
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  DesktopSection _section = DesktopSection.home;
  // Download and Calendario are built when first opened (no request at
  // start-up) and reload each time they're picked again.
  final Map<DesktopSection, int> _visits = {};

  void _select(DesktopSection s) => setState(() {
        if (s == DesktopSection.downloads || s == DesktopSection.calendar) {
          _visits[s] = (_visits[s] ?? 0) + 1;
        }
        _section = s;
      });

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

                return Row(
                  children: [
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
                    Expanded(
                      child: Stack(
                        children: [
                          RepaintBoundary(
                            child: IndexedStack(
                              index: _section.index,
                              children: [
                                // Every pane stays mounted here: the home's
                                // live-row poll has to be told when it stops
                                // being the one on screen.
                                _homePane(ps, active,
                                    _section == DesktopSection.home),
                                DesktopSearchScreen(
                                    visible: _section == DesktopSection.search,
                                    homePluginId: active?.pluginId),
                                const DesktopMyListPane(),
                                // IndexedStack keeps every child's State
                                // alive, so leaving this pane mounted would
                                // leave its DownloadsListCubit polling
                                // ListDownloads every 3 s for the rest of
                                // the session (it is rebuilt on every visit
                                // anyway — see _visits).
                                if (_section == DesktopSection.downloads)
                                  _lazyPane(DesktopSection.downloads,
                                      () => const DownloadsPage(embedded: true))
                                else
                                  const SizedBox.shrink(),
                                _lazyPane(
                                    DesktopSection.calendar,
                                    () => const CalendarScreen(
                                        embedded: true,
                                        openLive: showDesktopLiveDialog)),
                                const DesktopSettingsPane(),
                              ],
                            ),
                          ),
                          const Positioned(
                              left: 0,
                              right: 0,
                              bottom: 20,
                              child: Center(child: OfflineBanner())),
                        ],
                      ),
                    ),
                  ],
                );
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
        key: ValueKey(active.pluginId), plugin: active, visible: visible);
  }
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
