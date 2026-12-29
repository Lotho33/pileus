// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/di/injection.dart';
import '../core/theme/app_theme.dart';
import '../core/update/update_prompt.dart';
import '../core/utils/metrics.dart';
import '../features/audio/presentation/mini_player.dart';
import '../features/media/bloc/plugin_bloc.dart';
import '../features/media/presentation/calendar_screen.dart';
import 'mobile_live_sheet.dart';
import '../shared/widgets/offline_banner.dart';
import 'mobile_home_screen.dart';
import 'mobile_search_screen.dart';
import 'mobile_my_list_screen.dart';
import 'mobile_settings_screen.dart';

/// The app's home destination: a bottom-nav shell over Home / Cerca /
/// Impostazioni. Each tab keeps its state (IndexedStack). Replaces the old
/// AppBar + hamburger + Drawer.
class MobileShell extends StatefulWidget {
  final int initialTab;
  const MobileShell({super.key, this.initialTab = 0});

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  late int _tab = widget.initialTab;
  // The calendar tab is built when first opened (no request at start-up)
  // and reloads each time it's selected again.
  static const _calendarTab = 3;
  int _calendarVisits = 0;
  // «La mia lista» is built on first open for the same reason: its plugin
  // filter loads the plugin directory in initState, so mounting it with the
  // shell would ask for a list the user hasn't seen yet. Unlike the calendar
  // it needs no re-key — the saved titles load once for the session (MyList).
  static const _myListTab = 2;
  late bool _myListBuilt = widget.initialTab == _myListTab;
  DateTime? _lastBack;

  // PluginBloc's 30s poll feeds the home's plugin rows, and this shell keeps
  // every tab alive in one IndexedStack under a single route: a hidden tab
  // has no ModalRoute.isCurrent and no lifecycle event to stop it (see
  // LiveRowsRefresher's guards). So the poll is bracketed by the tab index,
  // through the same depth counter the player and AppLifecycleReactor use.
  bool _pollPaused = false;

  void _applyPollPause(int tab) {
    if (!getIt.isRegistered<PluginBloc>()) return;
    final bloc = getIt<PluginBloc>();
    if (tab == 0) {
      if (_pollPaused) {
        bloc.resumePolling();
        _pollPaused = false;
      }
    } else if (!_pollPaused) {
      bloc.pausePolling();
      _pollPaused = true;
    }
  }

  @override
  void initState() {
    super.initState();
    // Startup clock (Metrics.startup) ends on the home's first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => Metrics.homeShown());
    // "A newer release is out" (sideloaded APKs only: off in store builds),
    // as on the TV home, with the release page to download from.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybePromptForUpdate(context, download: true);
    });
  }

  void _onBack(bool didPop, Object? _) {
    if (didPop) return;
    // Back from another tab lands on Home first.
    if (_tab != 0) {
      setState(() => _tab = 0);
      _applyPollPause(0);
      return;
    }
    final now = DateTime.now();
    if (_lastBack != null &&
        now.difference(_lastBack!) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBack = now;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Premi di nuovo per uscire'),
      duration: Duration(seconds: 2),
      behavior: SnackBarBehavior.floating,
    ));
  }

  @override
  void dispose() {
    // The shell can go away while a tab other than Home is showing (logout
    // lands on /login): release the pause this state took, or the counter it
    // incremented would keep the poll down for the whole session.
    if (_pollPaused) _applyPollPause(0);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _onBack,
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        body: Stack(
          children: [
            IndexedStack(
              index: _tab,
              children: [
                MobileHomeScreen(visible: _tab == 0),
                MobileSearchScreen(visible: _tab == 1),
                _myListBuilt
                    ? const MobileMyListScreen()
                    : const SizedBox.shrink(),
                _calendarVisits == 0
                    ? const SizedBox.shrink()
                    : CalendarScreen(
                        key: ValueKey(_calendarVisits),
                        embedded: true,
                        openLive: showLiveSheet),
                const MobileSettingsScreen(),
              ],
            ),
            const Positioned(
                left: 0,
                right: 0,
                bottom: 12,
                child: Center(child: OfflineBanner())),
          ],
        ),
        bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
          const MiniPlayer(),
          NavigationBarTheme(
            data: NavigationBarThemeData(
              backgroundColor: AppTheme.surface,
              indicatorColor: AppTheme.primary.withValues(alpha: .20),
              labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: s.contains(WidgetState.selected)
                        ? AppTheme.textHigh
                        : AppTheme.textLow,
                  )),
            ),
            child: NavigationBar(
              height: 62,
              selectedIndex: _tab,
              onDestinationSelected: (i) {
                if (i == _calendarTab) _calendarVisits++;
                if (i == _myListTab) _myListBuilt = true;
                setState(() => _tab = i);
                _applyPollPause(i);
              },
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.home_outlined, color: AppTheme.textMid),
                  selectedIcon:
                      Icon(Icons.home_rounded, color: AppTheme.textHigh),
                  label: 'Home',
                ),
                NavigationDestination(
                  icon: Icon(Icons.search_rounded, color: AppTheme.textMid),
                  selectedIcon:
                      Icon(Icons.search_rounded, color: AppTheme.textHigh),
                  label: 'Cerca',
                ),
                NavigationDestination(
                  icon: Icon(Icons.bookmark_border_rounded,
                      color: AppTheme.textMid),
                  selectedIcon:
                      Icon(Icons.bookmark_rounded, color: AppTheme.textHigh),
                  // Short labels: five tabs leave about 80 dp each, and "La mia
                  // lista" / "Impostazioni" broke on two lines (more so with a
                  // larger system text size). The screens keep their full
                  // titles.
                  label: 'Lista',
                ),
                NavigationDestination(
                  icon: Icon(Icons.event_outlined, color: AppTheme.textMid),
                  selectedIcon:
                      Icon(Icons.event_rounded, color: AppTheme.textHigh),
                  label: 'Calendario',
                ),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined, color: AppTheme.textMid),
                  selectedIcon:
                      Icon(Icons.settings_rounded, color: AppTheme.textHigh),
                  label: 'Opzioni',
                ),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}
