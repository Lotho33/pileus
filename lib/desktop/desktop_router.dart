import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../core/router/auth_guard.dart';
import '../core/theme/app_theme.dart';
import '../features/audio/audio_controller.dart';
import '../features/audio/presentation/audio_routes.dart';
import '../features/downloads/presentation/downloads_page.dart';
import '../features/media/presentation/calendar_screen.dart';
import '../features/media/presentation/plugin_settings_screen.dart';
import '../features/remote/remote_cast.dart';
import '../features/remote/remote_control_screen.dart';
import 'audio/desktop_audio_frame.dart';
import 'widgets/desktop_narrow_page.dart';
import 'widgets/desktop_dialogs.dart';
import 'desktop_details_screen.dart';
import 'desktop_discovery_screen.dart';
import 'desktop_pairing_screen.dart';
import 'desktop_playback_screen.dart';
import 'desktop_profiles_screen.dart';
import 'desktop_shell.dart';
import 'desktop_splash_screen.dart';

// The page of something to hear opens in the shell, beside the menu; a film's
// over it.
Page<void> _page(GoRouterState state, Widget? audio, Widget Function() film) =>
    audio != null
        ? _forward(state, DesktopAudioForward(page: audio))
        : MaterialPage<void>(key: state.pageKey, child: film());

Page<void> _forward(GoRouterState state, Widget child) =>
    CustomTransitionPage<void>(
        key: state.pageKey,
        opaque: false,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        transitionsBuilder: (_, __, ___, child) => child,
        child: child);

/// Desktop router. Everything the desktop build navigates to is
/// desktop-native — no dependency on the TV/`lib/features/*/presentation`
/// screens. Directory/folder items have no dedicated desktop browse screen
/// yet (wiring one, instead of reusing the D-pad `/browse`, is a pending
/// desktop task) — meanwhile `/browse` is registered below so the shared
/// openCatalogItem() push a card makes for a directory item lands on a real
/// page instead of the "Pagina non trovata" error screen.
final GoRouter desktopRouter = _neverEmpty(GoRouter(
  initialLocation: '/splash',
  routes: [
    GoRoute(path: '/splash', builder: (_, __) => const DesktopSplashScreen()),
    GoRoute(
        path: '/discovery', builder: (_, __) => const DesktopDiscoveryScreen()),
    GoRoute(path: '/pairing', builder: (_, __) => const DesktopPairingScreen()),
    GoRoute(
        path: '/profiles', builder: (_, __) => const DesktopProfilesScreen()),
    // Everything after the sign-in: the player bar stays under all of it.
    ShellRoute(
      builder: (_, state, child) =>
          DesktopAudioFrame(path: state.uri.path, child: child),
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const DesktopShell()),
        GoRoute(
          path: '/details/:pluginId/:mediaId',
          pageBuilder: (_, state) {
            final pluginId = state.pathParameters['pluginId']!;
            // go_router percent-decodes the segment once (match.dart) and the
            // call sites encodeComponent it: decoding again would corrupt any
            // id holding a '%' and throw on an invalid escape.
            final mediaId = state.pathParameters['mediaId']!;
            final preview =
                state.extra is CatalogItem ? state.extra as CatalogItem : null;
            return _page(
                state,
                AudioRoutes.details(pluginId, mediaId, preview),
                () => DesktopDetailsScreen(
                    pluginId: pluginId, mediaId: mediaId, preview: preview));
          },
        ),
        // A directory item id: openCatalogItem() (shared with the desktop card,
        // hero and quick-info panel) pushes '/browse/<plugin>/<id>' for it on
        // every platform. Without this route the desktop push fell through to
        // errorBuilder.
        GoRoute(
          path: '/browse/:pluginId/:parentId',
          pageBuilder: (_, state) {
            final pluginId = state.pathParameters['pluginId']!;
            final parentId = state.pathParameters['parentId']!;
            final title = state.extra is String ? state.extra as String : '';
            return _page(
                state,
                AudioRoutes.browse(pluginId, parentId, title),
                () => DesktopDetailsScreen(
                    pluginId: pluginId, mediaId: parentId));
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
          pageBuilder: (_, state) {
            final pluginId = state.pathParameters['pluginId']!;
            final mediaId = state.pathParameters['mediaId']!;
            final extra = state.extra as Map<String, dynamic>?;
            final audio = AudioRoutes.launch(pluginId, mediaId, extra);
            if (audio != null) {
              return _forward(
                  state,
                  DesktopAudioForward(
                      run: () => AudioController.instance
                          .play([audio.$1], from: audio.$2)));
            }
            return MaterialPage<void>(
                key: state.pageKey,
                child: DesktopPlaybackScreen(
                    pluginId: pluginId, mediaId: mediaId, extra: extra));
          },
        ),
        GoRoute(path: '/downloads', builder: (_, __) => const DownloadsPage()),
        GoRoute(
            path: '/calendar',
            builder: (_, __) =>
                const CalendarScreen(openLive: showDesktopLiveDialog)),
        GoRoute(
            path: '/remote',
            builder: (_, __) =>
                const DesktopNarrowPage(child: RemoteControlScreen())),
        GoRoute(
          path: '/plugin-settings/:pluginId',
          builder: (_, state) {
            final extra = state.extra as Map<String, dynamic>?;
            return DesktopNarrowPage(
                child: PluginSettingsScreen(
              pluginId: state.pathParameters['pluginId']!,
              pluginName: extra?['pluginName'] as String? ?? '',
            ));
          },
        ),
      ],
    ),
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
));

// A pop too many takes the last page away: a black window with no way out.
// The home comes back instead.
GoRouter _neverEmpty(GoRouter router) {
  final pages = router.routerDelegate;
  pages.addListener(() {
    if (pages.currentConfiguration.isNotEmpty) return;
    scheduleMicrotask(() => router.go('/home'));
  });
  return router;
}
