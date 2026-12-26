// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../features/remote/remote_cast.dart';
import '../features/remote/remote_control_screen.dart';
import '../core/router/auth_guard.dart';

import '../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../features/audio/presentation/audio_routes.dart';
import '../features/audio/presentation/mini_player.dart';
import '../features/downloads/presentation/downloads_page.dart';
import '../features/media/presentation/browse_screen.dart';
import '../features/media/presentation/episode_detail_screen.dart';
import '../features/media/presentation/plugin_settings_screen.dart';
import 'mobile_details_screen.dart';
import 'mobile_discovery_screen.dart';
import 'mobile_orientation_observer.dart';
import 'mobile_pairing_screen.dart';
import 'mobile_playback_screen.dart';
import 'mobile_plugins_screen.dart';
import 'mobile_preferences_screen.dart';
import 'mobile_profile_settings_screen.dart';
import 'mobile_profiles_screen.dart';
import 'mobile_settings_screen.dart';
import 'mobile_shell.dart';
import 'mobile_splash_screen.dart';
import '../core/utils/perf_probes.dart';
import '../features/media/presentation/calendar_screen.dart';
import 'mobile_live_sheet.dart';

/// Mobile router. `/home` is the bottom-nav shell (Home / Cerca /
/// Impostazioni). Splash, discovery, pairing, profiles, home, search,
/// details, settings tree and player are mobile-native (`lib/mobile/`);
/// `/browse`, `/episode` and `/plugin-settings` still reuse the shared
/// `lib/features/media/presentation` screens (they lay out acceptably on a
/// phone even though they're D-pad-tuned).
final GoRouter mobileRouter = GoRouter(
  initialLocation: '/splash',
  observers: [MobileOrientationObserver(), PerfNavigatorObserver()],
  routes: [
    GoRoute(path: '/splash', builder: (_, __) => const MobileSplashScreen()),
    GoRoute(
        path: '/discovery', builder: (_, __) => const MobileDiscoveryScreen()),
    GoRoute(path: '/pairing', builder: (_, __) => const MobilePairingScreen()),
    GoRoute(
        path: '/profiles', builder: (_, __) => const MobileProfilesScreen()),
    GoRoute(path: '/home', builder: (_, __) => const MobileShell()),
    GoRoute(
      path: '/details/:pluginId/:mediaId',
      builder: (_, state) {
        final pluginId = state.pathParameters['pluginId']!;
        // go_router percent-decodes the segment once (match.dart) and the
        // call sites encodeComponent it: decoding again would corrupt any
        // id holding a '%' and throw on an invalid escape.
        final mediaId = state.pathParameters['mediaId']!;
        final preview =
            state.extra is CatalogItem ? state.extra as CatalogItem : null;
        return AudioRoutes.details(pluginId, mediaId, preview) ??
            WithMiniPlayer(
              child: MobileDetailsScreen(
                  pluginId: pluginId, mediaId: mediaId, preview: preview),
            );
      },
    ),
    GoRoute(
      path: '/browse/:pluginId/:parentId',
      builder: (_, state) {
        final pluginId = state.pathParameters['pluginId']!;
        final parentId = state.pathParameters['parentId']!;
        final title = state.extra as String? ?? '';
        return AudioRoutes.browse(pluginId, parentId, title) ??
            BrowseScreen(pluginId: pluginId, parentId: parentId, title: title);
      },
    ),
    GoRoute(
      path: '/episode/:pluginId/:mediaId',
      builder: (_, state) {
        final extra = state.extra as Map<String, dynamic>?;
        return EpisodeDetailScreen(
          pluginId: state.pathParameters['pluginId']!,
          mediaId: state.pathParameters['mediaId']!,
          episodeList:
              (extra?['episodeList'] as List?)?.cast<String>() ?? const [],
          episodeTitles:
              (extra?['episodeTitles'] as List?)?.cast<String>() ?? const [],
          episodeThumbs:
              (extra?['episodeThumbs'] as List?)?.cast<String>() ?? const [],
          episodeNumbers:
              (extra?['episodeNumbers'] as List?)?.cast<int>() ?? const [],
          seasonNumbers:
              (extra?['seasonNumbers'] as List?)?.cast<int>() ?? const [],
          episodeIndex: extra?['episodeIndex'] as int? ?? -1,
          allSeasonIds:
              (extra?['allSeasonIds'] as List?)?.cast<String>() ?? const [],
          allSeasonLabels:
              (extra?['allSeasonLabels'] as List?)?.cast<String>() ?? const [],
          seasonIndex: extra?['seasonIndex'] as int? ?? 0,
          showTitle: extra?['showTitle'] as String? ?? '',
        );
      },
    ),
    GoRoute(
      path: '/player/:pluginId/:mediaId',
      name: 'player',
      // "Guarda su TV" (remote_cast.dart): with a TV chosen the launch
      // goes there instead.
      redirect: (_, state) => RemoteCast.instance.redirectPlayer(
          state.pathParameters['pluginId']!,
          state.pathParameters['mediaId']!,
          state.extra),
      builder: (_, state) {
        final pluginId = state.pathParameters['pluginId']!;
        final mediaId = state.pathParameters['mediaId']!;
        final extra = state.extra as Map<String, dynamic>?;
        return AudioRoutes.player(pluginId, mediaId, extra) ??
            MobilePlaybackScreen(
                pluginId: pluginId, mediaId: mediaId, extra: extra);
      },
    ),
    GoRoute(
      path: '/plugin-settings/:pluginId',
      builder: (_, state) {
        final extra = state.extra as Map<String, dynamic>?;
        return PluginSettingsScreen(
          pluginId: state.pathParameters['pluginId']!,
          pluginName: extra?['pluginName'] as String? ?? '',
        );
      },
    ),
    GoRoute(
        path: '/settings', builder: (_, __) => const MobileSettingsScreen()),
    GoRoute(
        path: '/settings/profile',
        builder: (_, __) => const MobileProfileSettingsScreen()),
    GoRoute(
        path: '/settings/preferences',
        builder: (_, __) => const MobilePreferencesScreen()),
    GoRoute(
        path: '/settings/plugins',
        builder: (_, __) => const MobilePluginsScreen()),
    GoRoute(path: '/downloads', builder: (_, __) => const DownloadsPage()),
    GoRoute(
        path: '/remote', builder: (_, __) => const RemoteControlScreen()),
    GoRoute(
        path: '/calendar',
        builder: (_, __) => const CalendarScreen(openLive: showLiveSheet)),
  ],
  errorBuilder: (context, state) => Scaffold(
    backgroundColor: const Color(0xFF0D0D1A),
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Pagina non trovata',
              style: TextStyle(color: Colors.white, fontSize: 20)),
          const SizedBox(height: 8),
          Text('${state.uri}',
              style: const TextStyle(color: Colors.white38, fontSize: 12)),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => mobileRouter.go('/home'),
            child: const Text('Home'),
          ),
        ],
      ),
    ),
  ),
  redirect: (context, state) => authGuardRedirect(state),
);
