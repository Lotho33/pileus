import 'dart:async' show unawaited;

import 'package:get_it/get_it.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../config/server_config.dart';
import '../db/models/device_session.dart';
import '../grpc/auth_interceptor.dart';
import '../grpc/clients/auth_client.dart';
import '../grpc/clients/media_client.dart';
import '../grpc/episode_numbering.dart';
import '../grpc/grpc_channel.dart';
import '../grpc/host_resolver.dart';
import '../grpc/reconnectable_channel.dart';
import '../update/update_service.dart';
import '../utils/metrics.dart';
import '../utils/perf_log.dart';
import '../../features/auth/bloc/auth_bloc.dart';
import '../../features/auth/bloc/auth_event.dart';
import '../../features/auth/data/auth_repository.dart';
import '../../features/media/active_plugin_controller.dart';
import '../../features/media/bloc/continue_watching_bloc.dart';
import '../../features/media/bloc/continue_watching_event.dart';
import '../../features/media/bloc/details_bloc.dart';
import '../../features/media/bloc/discovery_bloc.dart';
import '../../features/media/bloc/plugin_bloc.dart';
import '../../features/media/bloc/plugin_event.dart';
import '../../features/media/data/media_repository.dart';
import '../../features/player/bloc/playback_bloc.dart';
import '../../features/player/content_view_mode.dart';
import '../../features/player/playback_episode_cache.dart';
import '../../features/player/stream_warmer.dart';
import '../../features/settings/bloc/profile_management_cubit.dart';
import '../../features/settings/bloc/settings_cubit.dart';
import '../../features/settings/data/settings_repository.dart';
import '../video_caps.dart';

final GetIt getIt = GetIt.instance;

// Tracks the channel currently backing AuthGrpcClient/MediaGrpcClient so
// rebuildGrpcClients can shut the old one down instead of leaking it — see
// rebuildGrpcClients for why this matters.
// Wraps either createGrpcChannel() result (native HTTP/2 or web
// GrpcWebClientChannel) behind the abstract ClientChannel interface, so this
// storage + the client ctors below stay web-compilable.
ReconnectableChannel? _currentChannel;

// Shared by every client so a deadline on any call can ask for a fresh
// connection — see StaleConnectionInterceptor.
final _connectionWatch =
    StaleConnectionInterceptor((reason) => reconnectGrpcChannel(reason));

/// Drops the current gRPC connection and opens a fresh one for new calls —
/// see ReconnectableChannel for when the old one can't be trusted. No-op on
/// web: gRPC-Web is one browser request per call, nothing long-lived to
/// replace.
void reconnectGrpcChannel(String reason) {
  if (kIsWeb) return;
  _currentChannel?.reconnect(reason);
  // A rebuild always aims at the host captured at startup, so a network
  // change mid-session would rebuild against a dead address forever — the
  // check below is what lets the app recover without a restart.
  unawaited(_rediscoverIfUnreachable(reason));
}

/// For who can't wait for a call to time out — the music, on leaving home:
/// looks for the server now, throttle aside, and moves the clients to where it
/// answers. True when it did answer at the address in use.
Future<bool> recoverServer(String reason) async {
  if (kIsWeb || _currentChannel == null) return true;
  final session = DeviceSession.readFrom(getIt<SharedPreferences>());
  final host = session?.grpcHost ?? '';
  if (host.isEmpty) return true;
  final port = session!.remote
      ? session.remotePort ?? ServerPorts.remoteHttps
      : (session.grpcPort ?? 0) > 0
          ? session.grpcPort!
          : ServerPorts.grpc;
  final up = await grpcPortProbe(host, port);
  // A connection opened on the network just left is dead even when the
  // address is still good.
  _currentChannel?.reconnect(reason);
  if (!up) {
    lastRediscoverCheck = null;
    await _rediscoverIfUnreachable(reason);
  }
  return up;
}

// Test seams for _rediscoverIfUnreachable: the real probe and resolver both
// do network I/O (raw TCP socket, UDP broadcast) a unit test can't run.
// Production leaves all three at their defaults.
@visibleForTesting
Future<bool> Function(String host, int port) grpcPortProbe = canReachGrpcPort;

@visibleForTesting
Future<String> Function() grpcHostResolver = () => resolveGrpcHost();

// A resolution is a ~3 s UDP+TCP race: bound it so a burst of timed-out calls
// (ReconnectableChannel already throttles the rebuilds themselves to 10 s)
// can't run it one after another.
@visibleForTesting
Duration rediscoverMinInterval = const Duration(seconds: 30);

// When the last check ran (null: never). Public so a test can start each case
// from a clean throttle.
@visibleForTesting
DateTime? lastRediscoverCheck;

// Only a bare IP literal is worth re-resolving: a name the user typed
// (myserver.ts.net) or a VPN hostname has no "other address" to move to, and
// a probe that fails on it says nothing about where the server went.
final _ipLiteralRe = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
bool _isIpLiteral(String host) =>
    host.contains(':') || _ipLiteralRe.hasMatch(host);

/// Re-resolves the server when the saved host stops answering, so a network
/// change mid-session (phone leaving home Wi-Fi, Tailscale dropped from the
/// notification shade) recovers on its own instead of every reconnect
/// rebuilding the channel against the same dead IP until the app restarts.
///
/// Cheap when nothing changed: one TCP connect, and only if a reconnect was
/// just requested and the last check is older than [rediscoverMinInterval].
/// Anything but a different reachable IP leaves the saved host untouched —
/// including remote mode, where resolveGrpcHost returns the saved host by
/// design. A different address takes the same path a discovery switch does
/// (_serverMoved), so clients, fingerprint and ports all follow.
Future<void> _rediscoverIfUnreachable(String reason) async {
  if (_currentChannel == null) return;
  final now = DateTime.now();
  final last = lastRediscoverCheck;
  if (last != null && now.difference(last) < rediscoverMinInterval) return;
  lastRediscoverCheck = now;
  String? saved;
  var port = ServerPorts.grpc;
  try {
    final session = DeviceSession.readFrom(getIt<SharedPreferences>());
    if (session == null || session.remote == true) return;
    saved = session.grpcHost;
    final learned = session.grpcPort;
    if (learned != null && learned > 0) port = learned;
  } catch (_) {}
  if (saved == null || saved.isEmpty || !_isIpLiteral(saved)) return;
  if (await grpcPortProbe(saved, port)) return;
  perf('grpc: $saved:$port unreachable after $reason, re-resolving host');
  final host = await grpcHostResolver();
  if (host != saved) await _serverMoved(host);
}

// Shared by every bloc/repo's `onProfileLocked` callback below, mirroring
// the equally-repeated SessionExpiredEvent dispatch — see grpc_errors.dart's
// isProfileLocked doc for what this responds to. AuthInterceptor.profileId
// is read fresh here (not captured) since it's the profile that was active
// when the call that failed was made.
// The background probe started by configureDependencies found the server at
// a different address than the saved one: point every client at it (same
// path as a server switch from discovery, the fingerprint and port as
// resolveGrpcHost just persisted them) and have the home catch up now
// instead of at the next 30 s poll.
Future<void> _serverMoved(String host) async {
  perf('grpc: server moved → $host');
  final session = DeviceSession.readFrom(getIt<SharedPreferences>());
  await rebuildGrpcClients(host,
      tlsFingerprint: session?.tlsFingerprint,
      grpcPort: session?.grpcPort,
      httpPort: session?.httpPort);
  if (getIt.isRegistered<PluginBloc>()) {
    getIt<PluginBloc>().add(const RefreshPluginsEvent(force: true));
  }
  if (getIt.isRegistered<ContinueWatchingBloc>()) {
    getIt<ContinueWatchingBloc>().add(const LoadContinueWatchingEvent());
  }
}

// Public: the screens that build their own DiscoveryBloc instead of taking
// the factory below (mobile/desktop home and search, AuthBloc's splash
// prewarm) need the very same dispatch — a bloc built without it swallows
// PROFILE_LOCKED silently, the row stays on DiscoveryLoading and nothing
// bounces back to the profile picker.
void dispatchProfileLocked() => getIt<AuthBloc>()
    .add(ProfileLockedEvent(getIt<AuthInterceptor>().profileId ?? ''));

Future<void> configureDependencies() async {
  // 1. Storage locale (device session / local profiles / layout cache / prefs)
  final prefs = await SharedPreferences.getInstance();
  getIt.registerSingleton<SharedPreferences>(prefs);
  Metrics.attach(prefs);
  Metrics.installFluidity();

  // 2. Interceptor JWT (singleton — aggiornato post-login)
  // Before the first request: the x-client-caps header every call carries.
  await VideoCaps.init();
  final interceptor = AuthInterceptor();
  getIt.registerSingleton<AuthInterceptor>(interceptor);
  // Player "Formato" remembered per content, per profile.
  contentViewModes.bind(prefs, () => interceptor.profileId);

  // 3. Canale gRPC — risolve host LAN/VPN in background: the saved host is
  // used right away and only replaced if the background probe finds the
  // server elsewhere (see resolveGrpcHostFast).
  final host = await resolveGrpcHostFast(_serverMoved);
  // resolveGrpcHost is a plain TCP reachability probe (no /pileus/info
  // round-trip), so the pinned TLS fingerprint — if any — comes from the
  // last time ServerDiscoveryScreen actually fetched /pileus/info and
  // saved it alongside grpcHost, not from this resolution itself.
  //
  // DeviceSession.readFrom is the same shared decode helper AuthRepository
  // uses internally — reused here rather than duplicating the JSON shape.
  String? tlsFingerprint;
  // The server's real gRPC port, learned from a previous /pileus/info or
  // UDP discovery round-trip (see DeviceSession.grpcPort's doc) — falls
  // back to the fixed default only when nothing was ever learned (a fresh
  // pairing, or an older server that didn't report it). LAN mode only —
  // remote mode below uses remotePort instead.
  var grpcPort = ServerPorts.grpc;
  // Remote server mode (see server_address.dart) — a mycelium
  // published on the public internet rather than found on the LAN.
  var remote = false;
  int? remotePort;
  int? httpPort;
  try {
    final session = DeviceSession.readFrom(prefs);
    tlsFingerprint = session?.tlsFingerprint;
    if (session?.grpcPort != null && session!.grpcPort! > 0) {
      grpcPort = session.grpcPort!;
    }
    remote = session?.remote ?? false;
    remotePort = session?.remotePort;
    httpPort = session?.httpPort;
  } catch (_) {}
  interceptor.setGrpcHost(host,
      remote: remote, remotePort: remotePort, httpPort: httpPort);
  final channel = ReconnectableChannel(() => createGrpcChannel(
        host: host,
        grpcPort: remote ? (remotePort ?? ServerPorts.remoteHttps) : grpcPort,
        httpPort: httpPort ?? ServerPorts.http,
        tlsFingerprint: remote ? null : tlsFingerprint,
        remote: remote,
      ));
  _currentChannel = channel;

  // 4. Client gRPC
  getIt.registerLazySingleton<AuthGrpcClient>(() =>
      AuthGrpcClient(channel, interceptor, connectionWatch: _connectionWatch));
  getIt.registerLazySingleton<MediaGrpcClient>(() =>
      MediaGrpcClient(channel, interceptor, connectionWatch: _connectionWatch));

  // 5. Repository
  getIt.registerLazySingleton<AuthRepository>(
    () => AuthRepository(
        prefs, getIt<AuthGrpcClient>(), getIt<AuthInterceptor>()),
  );
  getIt.registerLazySingleton<MediaRepository>(() {
    final repo = MediaRepository(prefs, getIt<AuthInterceptor>());
    repo.onSessionExpired =
        () => getIt<AuthBloc>().add(const SessionExpiredEvent());
    repo.onProfileLocked = dispatchProfileLocked;
    return repo;
  });
  // Session-long: its "already warmed" set must outlive the screens. The
  // repository is looked up per call — rebuildGrpcClients replaces it on a
  // server switch.
  getIt.registerLazySingleton<StreamWarmer>(() => StreamWarmer(
        warm: (p, s) => getIt<MediaRepository>().warmStream(p, s),
        canWarm: (p) => getIt<MediaRepository>().canWarm(p),
      ));
  getIt.registerLazySingleton<SettingsRepository>(
    () => SettingsRepository(
      getIt<SharedPreferences>(),
      getIt<AuthInterceptor>(),
      // Resolved per-call, not captured: AuthRepository is re-registered by
      // rebuildGrpcClients on a server switch.
      (pid, json) => getIt<AuthRepository>().setProfilePreferences(pid, json),
    ),
    dispose: (r) => r.dispose(),
  );
  // In-app "newer release available" check (best-effort, no-op unless
  // UpdateConfig is pointed at a GitHub repo — see core/update/).
  getIt.registerLazySingleton<UpdateService>(
    () => UpdateService(getIt<SharedPreferences>()),
    dispose: (s) => s.dispose(),
  );

  // 6. BLoC — AuthBloc è singleton: stato condiviso su tutte le schermate.
  // PluginBloc/ContinueWatchingBloc sono anch'essi lazy singleton (non più
  // factory) così AuthBloc può "svegliarli" dallo splash — prima che
  // HomeScreen sia montata — e HomeScreen ritrova la stessa istanza già
  // (o quasi) carica invece di ripartire da zero. Vanno azzerati con
  // resetLazySingleton su logout (vedi AuthBloc._onLogout/_onSessionExpired)
  // per non far trapelare i dati dell'account precedente al prossimo login.
  getIt.registerSingleton<AuthBloc>(AuthBloc(getIt<AuthRepository>()),
      dispose: (b) => b.close());
  getIt.registerLazySingleton<ContinueWatchingBloc>(
    () => ContinueWatchingBloc(getIt<MediaRepository>()),
    dispose: (b) => b.close(),
  );
  getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(
        getIt<MediaRepository>(),
        onSessionExpired: () =>
            getIt<AuthBloc>().add(const SessionExpiredEvent()),
        onProfileLocked: dispatchProfileLocked,
      ));
  getIt.registerFactory<DetailsBloc>(() => DetailsBloc(
        getIt<MediaRepository>(),
        onSessionExpired: () =>
            getIt<AuthBloc>().add(const SessionExpiredEvent()),
        onProfileLocked: dispatchProfileLocked,
      ));
  getIt.registerLazySingleton<PluginBloc>(
    () => PluginBloc(
      getIt<MediaRepository>(),
      onSessionExpired: () =>
          getIt<AuthBloc>().add(const SessionExpiredEvent()),
      onProfileLocked: dispatchProfileLocked,
    ),
    // PluginBloc._pollTimer (30s catalog poll) would otherwise keep firing
    // against a closed repository if a bare getIt.reset() ever tore this
    // down while it was already instantiated (today only
    // _StartupErrorApp._retry in main.dart) — same reasoning as
    // SettingsRepository/UpdateService above.
    dispose: (b) => b.close(),
  );
  // Mobile-only (Home/Cerca tab sync — see the class doc), registered here
  // like everything else so it's reset alongside the rest on logout; a
  // lazy singleton never instantiates at all on TV/desktop/web, which never
  // call getIt<ActivePluginController>().
  getIt.registerLazySingleton<ActivePluginController>(
      () => ActivePluginController());
  getIt.registerFactory<PlaybackBloc>(() => PlaybackBloc(
        getIt<MediaRepository>(),
        onSessionExpired: () =>
            getIt<AuthBloc>().add(const SessionExpiredEvent()),
        onProfileLocked: dispatchProfileLocked,
      ));
  getIt.registerFactory<SettingsCubit>(
      () => SettingsCubit(getIt<SettingsRepository>()));
  // No AuthRepository argument: the cubit resolves it from getIt per call,
  // so a rebuildGrpcClients() re-registration reaches it too (it outlives a
  // server switch while the profile settings screen stays open — see the
  // cubit's _repo getter).
  getIt.registerFactory<ProfileManagementCubit>(
    () => ProfileManagementCubit(
      onSessionExpired: () =>
          getIt<AuthBloc>().add(const SessionExpiredEvent()),
      onProfileLocked: dispatchProfileLocked,
      onForgetDevice: (id) => getIt<AuthBloc>().add(ForgetDeviceEvent(id)),
    ),
  );
}

/// Ricrea AuthGrpcClient e MediaGrpcClient sul nuovo host.
/// Chiamare dopo che ServerDiscoveryScreen ha salvato l'host.
///
/// [grpcPort]: the real port this server's gRPC service listens on, as
/// parsed from /pileus/info's `grpc_port` (see
/// DeviceSession.grpcPort's doc). Null/0 (an older server that didn't
/// report it) falls back to the fixed default, same as before this field
/// existed. LAN mode only — ignored when [remote] is true.
///
/// [remote]/[remotePort] (see server_address.dart): a mycelium
/// published on the public internet rather than found on the LAN — see
/// createGrpcChannel's own doc for how this changes the credentials.
Future<void> rebuildGrpcClients(
  String host, {
  String? tlsFingerprint,
  int? grpcPort,
  bool remote = false,
  int? remotePort,
  int? httpPort,
}) async {
  final interceptor = getIt<AuthInterceptor>();
  // `_grpcHost` is otherwise set once at startup (configureDependencies) and
  // never again — mycelium reads `x-http-host` (sent on every call, see
  // AuthInterceptor._inject) to build the image-proxy URLs in its catalog
  // responses. Without updating it here, switching server left every
  // request still advertising the *old* host: posters/fanart from the new
  // server's responses pointed at a host that was no longer reachable,
  // until the app was restarted (2026-09 audit).
  interceptor.setGrpcHost(host,
      remote: remote, remotePort: remotePort, httpPort: httpPort);
  // The player's prev/next episode-list cache is keyed by plugin+parent id
  // only — those ids belong to the server we're leaving, so drop them. Same
  // for the episode numbering noted from that server's answers: two mycelium
  // installs reuse the same plugin+series ids, and a server that doesn't
  // report the field (UNSPECIFIED never overwrites) leaves the old label on
  // the player overlay and the download options for the whole session.
  clearPlaybackEpisodeCache();
  EpisodeNumberings.clear();
  final prefs = getIt<SharedPreferences>();
  final oldChannel = _currentChannel;
  final channel = ReconnectableChannel(() => createGrpcChannel(
        host: host,
        grpcPort: remote
            ? (remotePort ?? ServerPorts.remoteHttps)
            : (grpcPort != null && grpcPort > 0)
                ? grpcPort
                : ServerPorts.grpc,
        httpPort: httpPort ?? ServerPorts.http,
        tlsFingerprint: remote ? null : tlsFingerprint,
        remote: remote,
      ));
  _currentChannel = channel;
  // Every call here used to leave the previous HTTP/2 connection open until
  // its own 30s idle timeout — harmless once, but re-discovery can happen
  // more than once per session (network change, retried scan), and each
  // leaked connection is a real cost on TV-box-class RAM. Fire-and-forget:
  // a graceful shutdown, errors ignored — nothing here should block getting
  // the new clients registered.
  if (oldChannel != null) {
    unawaited(oldChannel.shutdown().catchError((_) {}));
  }

  // No `await` on the unregisters: each one drops the registration
  // synchronously and none of these four has anything to dispose, so an
  // `await` here would only yield the event loop between the removal and the
  // re-registration below — a concurrent getIt<T>() landing in that gap (the
  // 30 s catalog poll, the PIN dialogs, the SettingsRepository callback)
  // would hit an unregistered type and throw. Keeping the swap synchronous
  // makes it atomic.
  if (getIt.isRegistered<AuthGrpcClient>()) {
    getIt.unregister<AuthGrpcClient>();
  }
  if (getIt.isRegistered<MediaGrpcClient>()) {
    getIt.unregister<MediaGrpcClient>();
  }
  if (getIt.isRegistered<AuthRepository>()) {
    getIt.unregister<AuthRepository>();
  }
  if (getIt.isRegistered<MediaRepository>()) {
    getIt.unregister<MediaRepository>();
  }

  getIt.registerLazySingleton<AuthGrpcClient>(() =>
      AuthGrpcClient(channel, interceptor, connectionWatch: _connectionWatch));
  getIt.registerLazySingleton<MediaGrpcClient>(() =>
      MediaGrpcClient(channel, interceptor, connectionWatch: _connectionWatch));
  getIt.registerLazySingleton<AuthRepository>(
    () => AuthRepository(
        prefs, getIt<AuthGrpcClient>(), getIt<AuthInterceptor>()),
  );
  getIt.registerLazySingleton<MediaRepository>(() {
    final repo = MediaRepository(prefs, getIt<AuthInterceptor>());
    repo.onSessionExpired =
        () => getIt<AuthBloc>().add(const SessionExpiredEvent());
    repo.onProfileLocked = dispatchProfileLocked;
    return repo;
  });

  // Aggiorna il repository nel bloc esistente senza ricrearlo —
  // così il BlocProvider.value in main.dart continua ad ascoltare il bloc corretto.
  if (getIt.isRegistered<AuthBloc>()) {
    getIt<AuthBloc>().repository = getIt<AuthRepository>();
  }
}
