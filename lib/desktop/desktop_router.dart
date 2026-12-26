// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../core/router/auth_guard.dart';
import '../core/theme/app_theme.dart';
import '../features/downloads/presentation/downloads_page.dart';
import '../features/media/presentation/calendar_screen.dart';
import 'widgets/desktop_dialogs.dart';
import 'desktop_details_screen.dart';
import 'desktop_discovery_screen.dart';
import 'desktop_pairing_screen.dart';
import 'desktop_playback_screen.dart';
import 'desktop_profiles_screen.dart';
import 'desktop_shell.dart';
import 'desktop_splash_screen.dart';

/// Desktop router. Everything the desktop build navigates to is
/// desktop-native — no dependency on the TV/`lib/features/*/presentation`
/// screens. Directory/folder items have no dedicated desktop browse screen
/// yet (wiring one, instead of reusing the D-pad `/browse`, is a pending
/// desktop task) — meanwhile `/browse` is registered below so the shared
/// openCatalogItem() push a card makes for a directory item lands on a real
/// page instead of the "Pagina non trovata" error screen.
final GoRouter desktopRouter = GoRouter(
  initialLocation: '/splash',
  routes: [
    GoRoute(path: '/splash', builder: (_, __) => const DesktopSplashScreen()),
    GoRoute(
        path: '/discovery', builder: (_, __) => const DesktopDiscoveryScreen()),
    GoRoute(path: '/pairing', builder: (_, __) => const DesktopPairingScreen()),
    GoRoute(
        path: '/profiles', builder: (_, __) => const DesktopProfilesScreen()),
    GoRoute(path: '/home', builder: (_, __) => const DesktopShell()),
    GoRoute(
      path: '/details/:pluginId/:mediaId',
      builder: (_, state) => DesktopDetailsScreen(
        pluginId: state.pathParameters['pluginId']!,
        // go_router percent-decodes the segment once (match.dart) and the
        // call sites encodeComponent it: decoding again would corrupt any
        // id holding a '%' and throw on an invalid escape.
        mediaId: state.pathParameters['mediaId']!,
        preview: state.extra is CatalogItem ? state.extra as CatalogItem : null,
      ),
    ),
    // A directory item id: openCatalogItem() (shared with the desktop card,
    // hero and quick-info panel) pushes '/browse/<plugin>/<id>' for it on
    // every platform. Without this route the desktop push fell through to
    // errorBuilder.
    GoRoute(
      path: '/browse/:pluginId/:parentId',
      builder: (_, state) => DesktopDetailsScreen(
        pluginId: state.pathParameters['pluginId']!,
        mediaId: state.pathParameters['parentId']!,
      ),
    ),
    GoRoute(
      path: '/player/:pluginId/:mediaId',
      name: 'player',
      builder: (_, state) => DesktopPlaybackScreen(
        pluginId: state.pathParameters['pluginId']!,
        mediaId: state.pathParameters['mediaId']!,
        extra: state.extra as Map<String, dynamic>?,
      ),
    ),
    GoRoute(path: '/downloads', builder: (_, __) => const DownloadsPage()),
    GoRoute(
        path: '/calendar',
        builder: (_, __) =>
            const CalendarScreen(openLive: showDesktopLiveDialog)),
  ],
  errorBuilder: (context, state) => Scaffold(
    backgroundColor: AppTheme.bg,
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
            onPressed: () => desktopRouter.go('/home'),
            child: const Text('Home'),
          ),
        ],
      ),
    ),
  ),
  redirect: (context, state) => authGuardRedirect(state),
);
