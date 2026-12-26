import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show PluginInfo;
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_event.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Regression test for AuthBloc._onAppStarted's `lockedDefault` gate.
///
/// proto/auth.proto documents ProfileResponse.device_trusted as persistent
/// trust that "persists across app restarts until revoked", and `unlocked` as
/// "no PIN, device trusted, or a valid session token". AuthRepository
/// .lockProfile() — called on switch-profile/logout — writes unlocked=false
/// while deliberately leaving deviceTrusted alone, so the two cached flags
/// diverge exactly the way the server's do. Gating the cold-start auto-entry
/// on `unlocked` alone therefore bounced a trusted family device to the
/// picker with the PIN dialog already open at every launch, even though the
/// server would have let that device straight in.

/// Scripted [AuthGrpcClient] — only the two profile-PIN calls these tests
/// drive, "subclass, don't mock" like the rest of the suite. Never reaches a
/// real channel.
class _ScriptedAuthGrpcClient extends AuthGrpcClient {
  _ScriptedAuthGrpcClient(super.channel, super.interceptor);

  final List<String> lockedProfiles = [];
  final List<bool> lockForgetDevice = [];

  @override
  Future<UnlockProfileResponse> unlockProfile(UnlockProfileRequest request) =>
      Future.value(UnlockProfileResponse(
        ok: true,
        // remember_device=false is the "just this time" one-off session: no
        // persistent trust, only the in-memory session token.
        deviceTrusted: request.rememberDevice,
      ));

  @override
  Future<LockProfileResponse> lockProfile(LockProfileRequest request) async {
    lockedProfiles.add(request.profileId);
    lockForgetDevice.add(request.forgetDevice);
    return LockProfileResponse(ok: true);
  }
}

/// Scripted [AuthRepository] — only what AuthBloc's cold-start path reads.
class _ScriptedAuthRepository extends AuthRepository {
  _ScriptedAuthRepository(
    this.session,
    this.profiles,
    SharedPreferences prefs,
    AuthGrpcClient client,
    AuthInterceptor interceptor,
  ) : super(prefs, client, interceptor);

  final DeviceSession? session;
  final List<LocalProfile> profiles;

  @override
  Future<DeviceSession?> getStoredSession() async => session;

  @override
  Future<List<LocalProfile>> getLocalProfiles() async => profiles;

  @override
  Future<void> syncRemoteHost() async {}
}

/// Empty-and-instant [MediaRepository] — enough for _onAppStarted's fast path
/// to warm PluginBloc/ContinueWatchingBloc and complete (see
/// auth_bloc_test.dart's identical helper).
class _EmptyMediaRepository extends MediaRepository {
  _EmptyMediaRepository(super.prefs, super.interceptor);

  @override
  Future<List<PluginInfo>> listPlugins() async => const [];

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];

  @override
  void releasePlayback() {}
}

LocalProfile _family() => LocalProfile()
  ..profileId = 'famiglia'
  ..profileName = 'Famiglia'
  ..pinProtected = true;

/// Seeds the profile cache the same key/format AuthRepository writes (its
/// private `_profilesKey`) so the unlock/lock sequence below runs against the
/// real repository code, not a hand-made cache.
Future<void> _seedCache(SharedPreferences prefs, LocalProfile profile) =>
    prefs.setString('local_profiles', jsonEncode([profile.toJson()]));

DeviceSession _session() => DeviceSession()
  ..isAuthorized = true
  ..deviceJwt = 'jwt-token-xxxxxxxxxxxxxx'
  ..lastActiveProfileId = 'famiglia';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late AuthInterceptor interceptor;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    interceptor = AuthInterceptor();
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    final mediaRepo = _EmptyMediaRepository(prefs, interceptor);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(mediaRepo),
        dispose: (b) => b.close());
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(mediaRepo),
        dispose: (b) => b.close());
  });

  tearDown(() async {
    await getIt.reset();
  });

  _ScriptedAuthGrpcClient buildClient() =>
      _ScriptedAuthGrpcClient(ClientChannel('localhost', port: 0), interceptor);

  /// Runs the reported sequence for real: unlock "Famiglia" with "ricorda su
  /// questo dispositivo", then leave the profile (lockProfile, as
  /// _lockActiveProfile does) — and hands back the cache that leaves behind.
  Future<List<LocalProfile>> trustedCacheAfterLock({
    required bool rememberDevice,
    bool forgetDevice = false,
  }) async {
    await _seedCache(prefs, _family());
    final repo = AuthRepository(prefs, buildClient(), interceptor);
    await repo.unlockProfile('famiglia', '1234',
        rememberDevice: rememberDevice);
    await repo.lockProfile('famiglia', forgetDevice: forgetDevice);
    return repo.getLocalProfiles();
  }

  Future<AuthState> coldStart(List<LocalProfile> profiles) async {
    final repo = _ScriptedAuthRepository(
        _session(), profiles, prefs, buildClient(), interceptor);
    final bloc = AuthBloc(repo);
    addTearDown(bloc.close);

    bloc.add(const AppStartedEvent(splashFloor: false));
    return bloc.stream.firstWhere((s) =>
        s is AuthenticatedState ||
        s is ProfileSelectionRequired ||
        s is ServerDiscoveryRequired);
  }

  test(
      'lockProfile after a remember-device unlock leaves the cached profile '
      'unlocked=false but still deviceTrusted=true — the two flags diverge, '
      'as they do server-side', () async {
    final cached = await trustedCacheAfterLock(rememberDevice: true);

    expect(cached.single.unlocked, isFalse);
    expect(cached.single.deviceTrusted, isTrue);
  });

  test(
      'cold start with that cache auto-enters the remembered profile: the '
      'device still holds persistent trust, so no PIN is needed (and none is '
      'sent) — not the picker with its PIN dialog open', () async {
    final cached = await trustedCacheAfterLock(rememberDevice: true);

    final state = await coldStart(cached);

    expect(state, isA<AuthenticatedState>());
    expect((state as AuthenticatedState).activeProfileId, 'famiglia');
  });

  test(
      'BASELINE — a remembered default with no persistent trust (one-off '
      'session, then locked/forget-device) still bounces to the picker with '
      'the PIN dialog open on it', () async {
    final cached =
        await trustedCacheAfterLock(rememberDevice: false, forgetDevice: true);
    expect(cached.single.deviceTrusted, isFalse);

    final state = await coldStart(cached);

    expect(state, isA<ProfileSelectionRequired>());
    expect((state as ProfileSelectionRequired).openPinForProfileId, 'famiglia');
  });
}
