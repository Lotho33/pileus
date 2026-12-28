import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, LogicalKeyboardKey, appFlavor;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:window_manager/window_manager.dart';

import 'main_mobile.dart' show runMobileApp;

import 'core/app_lifecycle.dart';
import 'core/di/injection.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_scale.dart';
import 'core/theme/app_theme.dart';
import 'shared/utils/back_dispatch.dart';
import 'core/grpc/clients/media_client.dart' show RemoteCommand, RemotePlay;
import 'features/audio/presentation/tv/tv_audio_host.dart';
import 'features/remote/remote_access_dialog.dart';
import 'features/remote/remote_receiver.dart';
import 'features/auth/bloc/auth_bloc.dart';
import 'features/auth/bloc/auth_state.dart';
import 'features/settings/data/settings_repository.dart';
import 'core/grpc/auth_interceptor.dart';
import 'core/device_profile.dart';
import 'core/motion.dart';
import 'core/perf_profile.dart';
import 'core/utils/error_hooks.dart';
import 'core/utils/metrics.dart';
import 'core/utils/perf_log.dart';
import 'core/utils/perf_probes.dart';
import 'features/player/android_video_settings.dart';
import 'shared/widgets/pileus_spinner.dart';

// kIsWeb must come first: on Flutter Web, defaultTargetPlatform reflects the
// browser's *host* OS (via user-agent sniffing), so a page opened in Chrome
// on Linux/macOS/Windows would otherwise read as "desktop" here too — and
// then reach for window_manager below, a desktop-only plugin with no web
// implementation. Its platform-channel call throws before runApp() is ever
// reached, which paints nothing at all (blank page, not even an error
// screen, since this runs ahead of the try/catch around configureDependencies).
bool _isDesktop() =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux);

// windowManager.setFullScreen() calls GTK's gtk_window_fullscreen(), which
// just *asks* the window manager to resize the window and returns before
// that resize actually happens — the real resize lands later, asynchronously,
// whenever the WM gets to it. The Flutter Linux engine itself has a
// synchronization timeout that waits for a rendered frame matching the new
// window size and tears the whole app down if it doesn't show up in time
// (baked into libflutter_linux_gtk.so — not something this project can
// patch). Calling it against an *already-visible* window (mid-session, or
// right after the default window has already shown its first frame) races
// that timeout.
//
// A plain setBounds() sidesteps the crash but isn't real fullscreen — under
// Wayland (incl. XWayland) a client can't just reposition/resize itself;
// only the compositor grants geometry changes, and it only listens to the
// actual xdg_toplevel "request fullscreen" protocol that setFullScreen()
// triggers, not an arbitrary setBounds() call. So this app needs the real
// thing, just requested before there's a visible frame to race against:
// window_manager's own documented pattern is to create the window hidden,
// configure it (including fullScreen) via waitUntilReadyToShow, and only
// call show() once that settles — no size transition to desync from.
Future<void> _enterNativeFullscreen() async {
  await windowManager.waitUntilReadyToShow(
    const WindowOptions(
      titleBarStyle: TitleBarStyle.hidden,
      fullScreen: true,
    ),
    () async {
      await windowManager.show();
      await windowManager.focus();
    },
  );
}

void main() async {
  Metrics.markAppStart();
  // `flutter run/build --flavor mobile` defaults to this entrypoint; hand
  // off to the phone/tablet UI so the `-t lib/main_mobile.dart` argument is
  // optional. `appFlavor` is a compile-time const, so the branch not taken
  // is tree-shaken out of each flavor's binary.
  if (appFlavor == 'mobile') {
    await runMobileApp();
    return;
  }
  // No `disableAnimations` override: when the user turns off animations in
  // Android's Developer options / accessibility settings, Flutter collapses
  // every implicit animation and route transition to near-instant. On the
  // low-power TV boxes this app targets that toggle is a deliberate way to
  // shed CPU/GPU load per frame — Pileus honours it rather than forcing its
  // own motion back on top.
  WidgetsFlutterBinding.ensureInitialized();
  installErrorHooks();
  // Bound decoded-image memory: TV boxes (Fire Stick & co.) have ~1 GB of RAM
  // and Flutter's default cache is 100 MB of decoded bitmaps. Also cap the
  // entry count (default 1000): the carousels window their rendering so only
  // ~15 posters are ever on screen, and hundreds of retained ui.Image
  // handles carry per-object overhead on top of the bytes they already count
  // toward the limit above.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 64 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 200;
  if (_isDesktop()) {
    await windowManager.ensureInitialized();
    await _enterNativeFullscreen();
  }
  try {
    await configureDependencies();
  } catch (e, st) {
    runApp(_StartupErrorApp(error: e, trace: st));
    return;
  }
  await applyStartupConfiguration();
  runApp(const PileusApp());
}

/// Everything the happy path configures *after* [configureDependencies]: the
/// lifecycle observer, the diagnostics/perf flags and the device profile
/// (TV / "hardware modesto"). Both startup paths run it — [main] and the
/// "Avvio non riuscito" retry — because the app-level globals it sets
/// (`tvUi`, `isAndroidTv`, `lowPowerUi`) and [AppLifecycleReactor.attach]
/// have no other caller: skipping it on a retry left the whole session with
/// the pointer/mouse plugin settings page instead of the D-pad one, no Watch
/// Next, and a poll/heartbeat that never pauses in the background.
Future<void> applyStartupConfiguration() async {
  // Shed background work (the 30 s plugin poll; the libmpv heartbeat via
  // AppLifecycleReactor.state) whenever the OS backgrounds the app.
  AppLifecycleReactor.instance.attach();
  // "Hardware modesto": shed shader/compositing work app-wide (see
  // core/perf_profile.dart) and shrink the decoded-image cache further —
  // these boxes are RAM-starved and the lowmemorykiller is active during
  // playback per device logs.
  final settings = getIt<SettingsRepository>();
  // Field diagnostics: silent in release unless the hidden toggle is on
  // (debug builds always trace). Set before the first perf()/jank sample.
  kPerfDiagnostics = kDebugMode || kProfileMode || settings.getDiagnostics();
  // Slow-frame sampler → `adb logcat` (grep `pileus/jank`); rate-limited,
  // no-ops when kPerfDiagnostics is false.
  installJankLogger();
  installMemoryProbe();
  // Never toggled by hand → let the hardware decide. Amlogic S905W/X-class
  // boxes (Tanix W2 & co., GLES2 Mali-450) can't sustain 1080p video +
  // Flutter compositing — the Vulkan path faults or the A/V clock drifts
  // seconds within a minute. Persist the result so the Preferenze toggle
  // reflects it and the user can still override.
  // Always read (not just on first launch): unlike the low-power flag below
  // — a one-time decision the user can override — `isTv` feeds a startup
  // condition every run (see the MaterialApp.router builder), so it can't
  // be skipped once the low-power flag has already been persisted.
  final profile = await readDeviceProfile();
  perf('main: device profile $profile');
  isAndroidTv = profile.isTv;
  // "Hardware modesto" is Automatico unless picked by hand. Up to 1.9.9 the
  // automatic choice was stored as a forced "on" at a weak box's first
  // launch: a stored value equal to today's check is that, not a choice, so
  // it goes back to Automatico, once.
  lowPowerAuto = profile.isWeak;
  if (!settings.isLowPowerAutoMigrated()) {
    if (settings.isLowPowerModeSet() &&
        settings.getLowPowerMode() == lowPowerAuto) {
      await settings.clearLowPowerMode();
    }
    await settings.setLowPowerAutoMigrated();
  }
  lowPowerUi =
      settings.isLowPowerModeSet() ? settings.getLowPowerMode() : lowPowerAuto;
  tvUi = true;
  // Read after tvUi and isAndroidTv are set: the default depends on them.
  uiAnimations = settings.getUiAnimations();
  applyAndroidVideoSettings(settings, tvSwitches: true);
  // The TV UI also runs on a desktop (Linux/Windows) through mpv.
  applyDesktopVideoSettings(settings);
  if (lowPowerUi) {
    PaintingBinding.instance.imageCache.maximumSizeBytes = 40 << 20;
    PaintingBinding.instance.imageCache.maximumSize = 140;
  }
}

class _StartupErrorApp extends StatefulWidget {
  final Object error;
  final StackTrace trace;
  const _StartupErrorApp({required this.error, required this.trace});

  @override
  State<_StartupErrorApp> createState() => _StartupErrorAppState();
}

class _StartupErrorAppState extends State<_StartupErrorApp> {
  bool _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    // configureDependencies() registers singletons — a second run would throw
    // "already registered", so wipe the container first.
    try {
      await getIt.reset();
    } catch (_) {}
    try {
      await configureDependencies();
      // Same configuration the first attempt ran: without it the app comes
      // up with `tvUi`/`isAndroidTv`/`lowPowerUi` at their defaults and with
      // no AppLifecycleReactor observer attached.
      await applyStartupConfiguration();
      runApp(const PileusApp());
    } catch (e, st) {
      runApp(_StartupErrorApp(error: e, trace: st));
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFF0D0D1A),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off_rounded,
                    color: Color(0xFFFF5252), size: 64),
                const SizedBox(height: 24),
                const Text(
                  'Avvio non riuscito',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Non è stato possibile inizializzare l\'app. Controlla la connessione e riprova.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: 15),
                ),
                const SizedBox(height: 12),
                Text(
                  widget.error.toString(),
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white38, fontSize: 13),
                ),
                const SizedBox(height: 28),
                if (_retrying)
                  PileusSpinner(
                      size: AppScale.spinnerS(context),
                      color: const Color(0xFF7C6AF7))
                else
                  ElevatedButton.icon(
                    autofocus: true,
                    onPressed: _retry,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Riprova'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF7C6AF7),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 28, vertical: 16),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PileusApp extends StatefulWidget {
  const PileusApp({super.key});

  @override
  State<PileusApp> createState() => _PileusAppState();
}

class _PileusAppState extends State<PileusApp> with WidgetsBindingObserver {
  // See PileusDesktopApp's identical field (mobile/desktop/web apps) for why
  // this exists: lets the listener below show a SnackBar regardless of which
  // route is on screen.
  final _scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    // Registered here, before MaterialApp builds its Router, so this
    // observer is consulted first when the Android system Back arrives on
    // the platform channel. That Back also reaches the app as a `goBack`
    // key event the focus tree already handled — so a single press
    // otherwise pops twice (only on Android; Linux has no platform back).
    WidgetsBinding.instance.addObserver(this);
    TvAudioHost.instance.attach();
    RemoteReceiver.instance.goHome = () => appRouter.go('/home');
    // A phone's "Guarda su TV": like resuming from Continue Watching (the
    // player rebuilds the episode list itself), over whatever was open — a
    // player included, which closes first.
    RemoteReceiver.instance.play = (RemotePlay p) {
      appRouter.go('/home');
      appRouter.push(
        '/player/${p.pluginId}/${Uri.encodeComponent(p.streamId)}',
        extra: remotePlayExtra(p),
      );
    };
    // A phone on another profile asks to drive this TV: over whatever is
    // on screen, the player included (it keeps playing).
    RemoteReceiver.instance.accessRequest = (RemoteCommand c) {
      final ctx = appRouter.routerDelegate.navigatorKey.currentContext;
      if (ctx != null) unawaited(showRemoteAccessRequest(ctx, c));
    };
    if (kIsWeb) {
      FocusManager.instance.addEarlyKeyEventHandler(_webRemoteBack);
      FocusManager.instance.addLateKeyEventHandler(_webBackFallback);
    }
  }

  @override
  void dispose() {
    if (kIsWeb) {
      FocusManager.instance.removeEarlyKeyEventHandler(_webRemoteBack);
      FocusManager.instance.removeLateKeyEventHandler(_webBackFallback);
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// TV web only. On Android a Back no focused widget handles still reaches
  /// the Router through the platform channel (`System.popRoute`); a TV
  /// browser has no such path, so with nothing (or the wrong thing) focused
  /// Back did nothing and the user was stuck. Late handlers run only when
  /// the focus tree left the event unhandled, so this never doubles a
  /// screen's own `onEsc`.
  KeyEventResult _webBackFallback(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    // Same call the Router's BackButtonDispatcher makes; honours PopScope.
    appRouter.routerDelegate.popRoute();
    return KeyEventResult.handled;
  }

  /// TV web: the remote's Back (bridged to `GoBack`, like Android TV's)
  /// gets Android's second path too — a router pop once the focus tree has
  /// run, unless a handler already acted on it through consumeBackEvent().
  /// Without it, Back on e.g. a home card only moved focus and the app
  /// could never reach "premi di nuovo per uscire". Keyboard Escape keeps
  /// the plain [_webBackFallback] (it also drives DismissIntent, which
  /// would pop twice here).
  KeyEventResult _webRemoteBack(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.goBack) {
      return KeyEventResult.ignored;
    }
    beginWebBackPress();
    scheduleMicrotask(() {
      if (!endWebBackPress()) appRouter.routerDelegate.popRoute();
    });
    return KeyEventResult.ignored;
  }

  // Remote control: polls only while the app is on screen and in a profile.
  bool _remoteAuthed = false;
  bool _foreground = true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && _remoteAuthed) {
      RemoteReceiver.instance.start();
    } else if (!_foreground) {
      RemoteReceiver.instance.stop();
    }
  }

  @override
  Future<bool> didPopRoute() async {
    // true = "handled, don't pop". Swallow when a key-path Back handler just
    // acted on this same press (see back_dispatch.dart); otherwise return
    // false to let the Router / PopScope handle it (e.g. app-exit from the
    // root route, or a device that only delivers the platform back).
    return !consumeBackEvent();
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider<AuthBloc>.value(
      value: getIt<AuthBloc>(),
      child: BlocListener<AuthBloc, AuthState>(
        listener: (context, state) {
          if (state is AuthenticatedState) {
            getIt<AuthInterceptor>()
                .setCredentials(state.jwt, state.activeProfileId);
          } else if (state is DevicePairingRequired) {
            getIt<AuthInterceptor>().clear();
          }
          // Remote control from a phone (remote_receiver.dart): listening
          // while paired and inside a profile.
          if (state is AuthenticatedState) {
            _remoteAuthed = true;
            if (_foreground) RemoteReceiver.instance.start();
          } else if (state is DevicePairingRequired ||
              state is ServerDiscoveryRequired ||
              state is ProfileSelectionRequired) {
            _remoteAuthed = false;
            RemoteReceiver.instance.stop();
          }
          // Forces navigation back to the start of the auth flow no matter
          // how deep the user currently is (home, player, settings, ...) —
          // previously only splash_screen.dart and server_discovery_screen.dart
          // listened for these two states, both screens that are never
          // mounted again once the user reaches /home. A session expiring
          // mid-use (SessionExpiredEvent, dispatched from several repository
          // clients on an auth error) — or a manual logout — cleared
          // credentials with nothing to actually navigate the user away,
          // leaving them stranded on a now-unauthenticated screen. appRouter
          // is used directly (not context.go) since this listener's own
          // context sits above MaterialApp.router, with no GoRouter in its
          // ancestry yet.
          if (state is DevicePairingRequired) {
            appRouter.go('/pairing');
            if (state.reason != null) {
              _scaffoldMessengerKey.currentState
                  ?.showSnackBar(SnackBar(content: Text(state.reason!)));
            }
          } else if (state is ServerDiscoveryRequired) {
            appRouter.go('/discovery');
          } else if (state is ProfileSelectionRequired) {
            // Same reasoning as above but for SwitchProfileEvent (see
            // profile_settings_screen.dart's "Cambia profilo" row) — that
            // can fire from deep inside /settings, way past the screens
            // (device_pairing_screen.dart, splash_screen.dart) that already
            // had their own local listener for this state.
            appRouter.go('/profiles');
          }
        },
        child: MaterialApp.router(
          title: 'Pileus',
          debugShowCheckedModeBanner: false,
          scaffoldMessengerKey: _scaffoldMessengerKey,
          // No fixed design canvas / letterboxing here on purpose — Pileus
          // needs to look right on whatever aspect ratio a real TV or
          // monitor actually has (16:9 is the common case, not a
          // guarantee), so every screen sizes itself from the real
          // MediaQuery (mostly height-anchored: sh * ratio) and reflows
          // instead of scaling a fixed canvas with bars on the sides.
          // Text scaling on desktop must NOT compound with that proportional
          // sizing, or the result is quadratic: a smaller window shrinks text
          // twice and a 4K window grows it twice. So the readability
          // multiplier is a fixed 1.35 with only a *tight* window-height trim
          // (0.85‥1.0) — never a runaway. On Android TV the system density
          // already normalizes every panel (FHD/QHD/UHD) to ~960×540 dp, so a
          // fixed logical size looks identical on 1080p and 4K — leave text
          // untouched there. That normalization is a TV-firmware thing, not
          // an Android thing: a phone/tablet reports its own real logical
          // size, same as desktop, so it needs the same boost — `isAndroidTv`
          // (native FEATURE_LEANBACK/UiModeManager check, see
          // device_profile.dart) is what actually distinguishes them, not
          // `Platform.isAndroid` on its own (2026-09 audit: every non-TV
          // Android device was silently skipping this and reading small).
          //
          // 2026-11: that boost now only reaches a non-TV Android device
          // running this TV build. The TV web build (webOS/Tizen) and the
          // Linux preview used to get it too — text 35% larger than the
          // sh-proportional boxes around it — and every TV now draws on the
          // same 540-high canvas (see _TvCanvas), so fixed-px sizes match
          // the AppScale ones on every panel and density.
          builder: (ctx, child) {
            // kIsWeb short-circuits before Platform.isAndroid: dart:io's
            // Platform throws at runtime on web (see _isDesktop above for
            // the same class of bug).
            if (!kIsWeb && Platform.isAndroid && !isAndroidTv) {
              final mq = MediaQuery.of(ctx);
              final base = mq.textScaler.scale(1.0);
              final trim = (mq.size.height / 1080.0).clamp(0.85, 1.0);
              return MediaQuery(
                data: mq.copyWith(
                  textScaler: TextScaler.linear(base * 1.35 * trim),
                ),
                child: child!,
              );
            }
            // Android (TV): compensate for HDMI overscan — many TVs/boxes
            // crop the outer few % of the frame, so a full-bleed UI (home
            // hero, player) loses its edges. Desktop has no overscan, which
            // is why only desktop looked right. Inset amount is user-tunable
            // in Preferenze; the ValueListenable lets that slider reflow the
            // whole app live instead of on next launch. See
            // SettingsRepository.overscan.
            return ValueListenableBuilder<double>(
              valueListenable: getIt<SettingsRepository>().overscan,
              child: _TvCanvas(child: child!),
              builder: (ctx, pct, inner) {
                if (pct <= 0) return inner!;
                final mq = MediaQuery.of(ctx);
                final dx = mq.size.width * pct / 100.0;
                final dy = mq.size.height * pct / 100.0;
                // Shrink the reported size too, not just the paint box —
                // every screen scales itself off MediaQuery height
                // (AppScale.sh), so it has to see the usable area or it
                // lays out for the full panel inside a smaller box and
                // overflows.
                return MediaQuery(
                  data: mq.copyWith(
                    size: Size(mq.size.width - 2 * dx, mq.size.height - 2 * dy),
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: dx, vertical: dy),
                    child: inner,
                  ),
                );
              },
            );
          },
          // On web this app is only ever the TV build (main_web_tv.dart), so
          // it needs the native D-pad key map, not Flutter's web one.
          shortcuts: kIsWeb ? _tvWebShortcuts : null,
          theme: AppTheme.dark(),
          routerConfig: appRouter,
        ),
      ),
    );
  }
}

/// One logical canvas for every TV: [designHeight] dp tall, width following
/// the panel's own aspect ratio (so still no letterboxing), scaled up or
/// down to the real screen.
///
/// The TV screens mix two kinds of size: AppScale's `sh * ratio` ones, which
/// follow the screen height anyway, and plain logical px (dialog widths, the
/// player's seek-bar labels, the PIN pad, the episode banner, every const
/// EdgeInsets…). The latter were tuned on Fire TV / MiTV, where the system
/// density turns a 1080p or 4K panel into 960×540 dp. A box whose firmware
/// reports another density — 1280×720 dp (hdpi), 1920×1080 dp (mdpi, common
/// on cheap boxes), a TV browser at 1920×1080 or 1280×720 CSS px — drew
/// those px 1.33–2× smaller relative to everything else: tiny dialogs and
/// labels next to normally-sized rows. Normalizing the canvas makes both
/// kinds of size agree everywhere.
///
/// devicePixelRatio is scaled by the same factor, so decode sizes
/// (image_sizing.dart's cacheWidthFor/backdropCacheWidth) and anything else
/// asking for physical pixels still gets the real panel resolution.
class _TvCanvas extends StatelessWidget {
  static const double designHeight = 540;
  final Widget child;
  const _TvCanvas({required this.child});

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final h = mq.size.height;
    if (h <= 0 || mq.size.width <= 0) return child;
    final k = h / designHeight;
    if ((k - 1).abs() < 0.01) return child;
    final logical = Size(mq.size.width / k, designHeight);
    return FittedBox(
      fit: BoxFit.fill,
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(
        size: logical,
        child: MediaQuery(
          data: mq.copyWith(
            size: logical,
            devicePixelRatio: mq.devicePixelRatio * k,
            padding: mq.padding / k,
            viewPadding: mq.viewPadding / k,
            viewInsets: mq.viewInsets / k,
            systemGestureInsets: mq.systemGestureInsets / k,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Flutter's web defaults map the arrows to [ScrollIntent] (browser-page
/// parity) instead of [DirectionalFocusIntent]. Every TV screen leans on the
/// latter for any arrow its `onKeyEvent`/`TvFocusable` leaves `ignored` — on
/// webOS/Tizen those arrows scrolled the enclosing list instead, pushing the
/// focused card off-screen ("nothing focused") or doing nothing at all
/// outside a Scrollable ("can't reach that part of the screen"). Enter/Select
/// also only fired [ButtonActivateIntent] there, not [ActivateIntent].
final Map<ShortcutActivator, Intent> _tvWebShortcuts = {
  ...WidgetsApp.defaultShortcuts,
  const SingleActivator(LogicalKeyboardKey.arrowUp):
      const DirectionalFocusIntent(TraversalDirection.up),
  const SingleActivator(LogicalKeyboardKey.arrowDown):
      const DirectionalFocusIntent(TraversalDirection.down),
  const SingleActivator(LogicalKeyboardKey.arrowLeft):
      const DirectionalFocusIntent(TraversalDirection.left),
  const SingleActivator(LogicalKeyboardKey.arrowRight):
      const DirectionalFocusIntent(TraversalDirection.right),
  const SingleActivator(LogicalKeyboardKey.enter): const ActivateIntent(),
  const SingleActivator(LogicalKeyboardKey.numpadEnter): const ActivateIntent(),
  const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
};
