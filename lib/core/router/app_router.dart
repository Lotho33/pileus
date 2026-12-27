// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../motion.dart';
import '../perf_profile.dart';
import '../utils/perf_probes.dart';
import '../../shared/utils/back_dispatch.dart';
import 'auth_guard.dart';

import '../../features/audio/presentation/tv/tv_audio_pages.dart'
    show TvAudioRoutes;
import '../../features/auth/presentation/device_pairing_screen.dart';
import '../../features/auth/presentation/server_discovery_screen.dart';
import '../../features/auth/presentation/profile_selection_screen.dart';
import '../../features/downloads/bloc/download_options_cubit.dart'
    show DownloadTarget, DownloadBatchGroup;
import '../../features/downloads/presentation/tv_download_options_screen.dart';
import '../../features/downloads/presentation/tv_downloads_screen.dart';
import '../../features/media/presentation/browse_screen.dart';
import '../../features/media/presentation/details_screen.dart';
import '../../features/media/presentation/episode_detail_screen.dart';
import '../../features/media/presentation/home_screen.dart';
import '../../features/media/presentation/calendar_screen.dart';
import '../../features/media/presentation/my_list_screen.dart';
import '../../features/media/presentation/plugin_settings_screen.dart';
import '../../features/media/presentation/search_screen.dart';
import '../../features/player/presentation/playback_screen.dart';
import '../../features/settings/presentation/preferences_screen.dart';
import '../../features/settings/presentation/profile_settings_screen.dart';
import '../../features/settings/presentation/settings_plugins_screen.dart';
import '../../features/settings/presentation/settings_screen.dart';
import '../../shared/presentation/splash_screen.dart';

// THE screen transition — used for every route so navigating anywhere in
// the app looks identical (the auth flow and /home used to get a different,
// longer plain fade). 200ms, symmetric forward/back, no slide: a pure
// cross-fade paired with a very small scale-up (0.97→1.0, well short of a
// slide) that gives incoming content a "settling into place" feel.
Page<T> _fadePage<T>(GoRouterState state, Widget child) {
  // "Hardware modesto" or the "Animazioni (BETA)" switch off: no route
  // transition at all. The fade/scale composites the incoming screen into an
  // offscreen layer for 200ms right while it's doing its heaviest build —
  // worst possible overlap on a weak, RAM-starved box. Instant swap instead.
  final instant = lowPowerUi || !uiAnimations;
  final swap = instant ? Duration.zero : const Duration(milliseconds: 200);
  return CustomTransitionPage<T>(
    key: state.pageKey,
    // Route name = location: what PerfNavigatorObserver logs.
    name: state.matchedLocation,
    child: child,
    transitionDuration: swap,
    reverseTransitionDuration: swap,
    transitionsBuilder: (_, animation, __, child) {
      if (instant) return child;
      // Fade only — the old 0.97→1.0 ScaleTransition put a transform on the
      // whole incoming screen for 200ms right as it does its heaviest
      // build; the fade alone reads just as smooth for a fraction of the
      // compositing cost.
      return FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: child,
      );
    },
  );
}

final GoRouter appRouter = GoRouter(
  initialLocation: '/splash',
  observers: [PerfNavigatorObserver(), BackPressNavObserver()],
  routes: [
    GoRoute(
      path: '/splash',
      builder: (_, __) => const SplashScreen(),
    ),
    GoRoute(
      path: '/discovery',
      pageBuilder: (_, state) =>
          _fadePage(state, const ServerDiscoveryScreen()),
    ),
    GoRoute(
      path: '/pairing',
      pageBuilder: (_, state) => _fadePage(state, const DevicePairingScreen()),
    ),
    GoRoute(
      path: '/profiles',
      pageBuilder: (_, state) =>
          _fadePage(state, const ProfileSelectionScreen()),
    ),
    GoRoute(
      path: '/home',
      pageBuilder: (_, state) => _fadePage(state, const HomeScreen()),
    ),
    GoRoute(
      path: '/details/:pluginId/:mediaId',
      pageBuilder: (_, state) => _fadePage(
          state,
          TvAudioRoutes.details(state.pathParameters['pluginId']!,
                  state.pathParameters['mediaId']!, state.extra) ??
              DetailsScreen(
                pluginId: state.pathParameters['pluginId']!,
                // go_router percent-decodes the segment once (match.dart) and the
                // call sites encodeComponent it: decoding again would corrupt any
                // id holding a '%' and throw on an invalid escape.
                mediaId: state.pathParameters['mediaId']!,
              )),
    ),
    GoRoute(
      path: '/browse/:pluginId/:parentId',
      pageBuilder: (_, state) => _fadePage(
          state,
          TvAudioRoutes.browse(
                  state.pathParameters['pluginId']!,
                  state.pathParameters['parentId']!,
                  state.extra as String? ?? '') ??
              BrowseScreen(
                pluginId: state.pathParameters['pluginId']!,
                parentId: state.pathParameters['parentId']!,
                title: state.extra as String? ?? '',
              )),
    ),
    GoRoute(
      path: '/episode/:pluginId/:mediaId',
      pageBuilder: (_, state) {
        final extra = state.extra as Map<String, dynamic>?;
        return _fadePage(
            state,
            EpisodeDetailScreen(
              pluginId: state.pathParameters['pluginId']!,
              mediaId: state.pathParameters['mediaId']!,
              episodeList:
                  (extra?['episodeList'] as List?)?.cast<String>() ?? const [],
              episodeTitles:
                  (extra?['episodeTitles'] as List?)?.cast<String>() ??
                      const [],
              episodeThumbs:
                  (extra?['episodeThumbs'] as List?)?.cast<String>() ??
                      const [],
              episodeNumbers:
                  (extra?['episodeNumbers'] as List?)?.cast<int>() ?? const [],
              seasonNumbers:
                  (extra?['seasonNumbers'] as List?)?.cast<int>() ?? const [],
              episodeIndex: extra?['episodeIndex'] as int? ?? -1,
              allSeasonIds:
                  (extra?['allSeasonIds'] as List?)?.cast<String>() ?? const [],
              allSeasonLabels:
                  (extra?['allSeasonLabels'] as List?)?.cast<String>() ??
                      const [],
              seasonIndex: extra?['seasonIndex'] as int? ?? 0,
              showTitle: extra?['showTitle'] as String? ?? '',
            ));
      },
    ),
    GoRoute(
      path: '/player/:pluginId/:mediaId',
      pageBuilder: (_, state) => _fadePage(
          state,
          TvAudioRoutes.player(state.pathParameters['pluginId']!,
                  state.pathParameters['mediaId']!, state.extra) ??
              PlaybackScreen(
                pluginId: state.pathParameters['pluginId']!,
                mediaId: state.pathParameters['mediaId']!,
              )),
    ),
    GoRoute(
      path: '/search/:pluginId',
      pageBuilder: (_, state) {
        final extra = state.extra as Map<String, dynamic>?;
        return _fadePage(
            state,
            SearchScreen(
              pluginId: state.pathParameters['pluginId']!,
              pluginName: extra?['pluginName'] as String? ?? '',
              initialQuery: extra?['initialQuery'] as String? ?? '',
            ));
      },
    ),
    GoRoute(
      path: '/plugin-settings/:pluginId',
      pageBuilder: (_, state) {
        final extra = state.extra as Map<String, dynamic>?;
        return _fadePage(
            state,
            PluginSettingsScreen(
              pluginId: state.pathParameters['pluginId']!,
              pluginName: extra?['pluginName'] as String? ?? '',
            ));
      },
    ),
    GoRoute(
      path: '/mylist',
      pageBuilder: (_, state) => _fadePage(state, const MyListScreen()),
    ),
    GoRoute(
      path: '/calendar',
      pageBuilder: (_, state) => _fadePage(state, const CalendarScreen()),
    ),
    GoRoute(
      path: '/settings',
      pageBuilder: (_, state) => _fadePage(state, const SettingsScreen()),
    ),
    GoRoute(
      path: '/settings/profile',
      pageBuilder: (_, state) =>
          _fadePage(state, const ProfileSettingsScreen()),
    ),
    GoRoute(
      path: '/settings/preferences',
      pageBuilder: (_, state) => _fadePage(state, const PreferencesScreen()),
    ),
    GoRoute(
      path: '/settings/plugins',
      pageBuilder: (_, state) =>
          _fadePage(state, const SettingsPluginsScreen()),
    ),
    GoRoute(
      path: '/downloads',
      pageBuilder: (_, state) => _fadePage(state, const TvDownloadsScreen()),
    ),
    GoRoute(
      path: '/download-options',
      pageBuilder: (_, state) {
        final extra = state.extra as Map<String, dynamic>? ?? const {};
        final pluginId = extra['pluginId'] as String? ?? '';
        final target = extra['target'] as DownloadTarget?;
        // extra lives in memory only: a deep link, a TV-web URL reload or a
        // plain go() lands here with nothing to render, and the pageBuilder
        // runs outside errorBuilder — so fall back to the not-found page
        // instead of casting null and crashing the route.
        if (pluginId.isEmpty || target == null) {
          return _fadePage(state, _RouteNotFound(uri: state.uri));
        }
        return _fadePage(
            state,
            TvDownloadOptionsScreen(
              pluginId: pluginId,
              preferredSourceLabel:
                  extra['preferredSourceLabel'] as String? ?? '',
              target: target,
              batchGroups:
                  extra['batchGroups'] as List<DownloadBatchGroup>? ?? const [],
            ));
      },
    ),
  ],
  errorBuilder: (context, state) => _RouteNotFound(uri: state.uri),
  redirect: (context, state) => authGuardRedirect(state),
);

class _RouteNotFound extends StatelessWidget {
  final Uri uri;
  const _RouteNotFound({required this.uri});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D0D1A),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.explore_off_rounded,
                color: Color(0xFF7C6AF7), size: 56),
            const SizedBox(height: 20),
            const Text('Pagina non trovata',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(uri.toString(),
                style: const TextStyle(color: Colors.white38, fontSize: 13)),
            const SizedBox(height: 24),
            FilledButton.icon(
              autofocus: true,
              onPressed: () => context.go('/home'),
              icon: const Icon(Icons.home_rounded),
              label: const Text('Torna alla home'),
            ),
          ],
        ),
      ),
    );
  }
}
