import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt, rebuildGrpcClients;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/bloc/profile_management_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Regression: ProfileManagementCubit used to take the AuthRepository in its
// constructor and keep it forever. rebuildGrpcClients() — run by the
// background "server moved" probe and by useServer/connectRemoteServer —
// shuts the old gRPC channel down and re-registers a new AuthRepository
// (injection.dart); the captured reference kept failing with UNAVAILABLE
// ("Channel shutting down.") on every profile operation, permanently, while
// the profile settings screen stayed open. The cubit now resolves
// AuthRepository from getIt per call (same idiom as MediaRepository._client),
// and the factory below mirrors production's injection.dart wiring.

/// The pre-switch AuthRepository: every call fails the way a client on a
/// channel that rebuildGrpcClients() has just shut down does — code 14
/// UNAVAILABLE, "Channel shutting down." (the audit's PROBE 2b).
class _ShutDownAuthRepository extends AuthRepository {
  _ShutDownAuthRepository(SharedPreferences prefs)
      : super(
            prefs,
            AuthGrpcClient(
                ClientChannel('localhost', port: 0), AuthInterceptor()),
            AuthInterceptor());

  GrpcError get _shutDown =>
      const GrpcError.custom(StatusCode.unavailable, 'Channel shutting down.');

  @override
  Future<List<LocalProfile>> getLocalProfiles() => Future.error(_shutDown);

  @override
  Future<DeviceSession?> getStoredSession() => Future.error(_shutDown);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() async => getIt.reset());

  test(
      'a ProfileManagementCubit built before a server switch follows the '
      'AuthRepository that rebuildGrpcClients registers afterwards', () async {
    await prefs.setString(
        'local_profiles',
        jsonEncode([
          (LocalProfile()
                ..profileId = 'p1'
                ..profileName = 'Profile p1')
              .toJson(),
        ]));
    await DeviceSession.writeTo(
        prefs,
        DeviceSession()
          ..deviceId = 'd1'
          ..deviceJwt = 'jwt'
          ..isAuthorized = true);

    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
    // The repo registered before the switch — the one the background probe
    // is about to orphan.
    getIt.registerLazySingleton<AuthRepository>(
        () => _ShutDownAuthRepository(prefs));
    // Same factory wiring as production (injection.dart): the profile
    // settings screen's BlocProvider builds the cubit through it.
    getIt.registerFactory<ProfileManagementCubit>(
        () => ProfileManagementCubit());
    final cubit = getIt<ProfileManagementCubit>();
    addTearDown(cubit.close);

    // The real rebuild path: shuts the old channel down, unregisters
    // AuthRepository and re-registers it on a new channel (injection.dart).
    await rebuildGrpcClients('10.1.2.3');

    // The screen is still open and reloads: this must go through the NEW
    // repo. Before the fix the cubit kept the orphaned one and every
    // operation ended in ProfileMgmtError ("Channel shutting down.") —
    // permanently, until the user left the screen and came back.
    await cubit.load('p1');
    expect(cubit.state, isA<ProfileMgmtLoaded>());

    // A write operation too (prefs-only), not just the reload.
    await cubit.setDefault(true);
    expect(cubit.state, isA<ProfileMgmtLoaded>());
    expect((cubit.state as ProfileMgmtLoaded).isDefault, isTrue);
    expect(DeviceSession.readFrom(prefs)?.lastActiveProfileId, 'p1');
  });
}
