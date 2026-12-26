import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show PluginInfo, RemotePlayerState, RemotePlayerState_Phase, RemoteTarget;
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_event.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/remote/remote_cast.dart';
import 'package:pileus/mobile/mobile_app.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Guarda su TV" (lib/features/remote/remote_cast.dart) keeps the chosen TV
/// in a process-wide `ValueNotifier`, and the phone's `/player` redirect
/// (mobile_router.dart) only checks that it is non-null. It is the session's
/// choice, so leaving the session must drop it: otherwise the next launch is
/// sent to the previous session's TV (`not_allowed`/`offline`/`self`) instead
/// of opening on the phone.
///
/// The real [AuthBloc] plus the real root widget ([PileusMobileApp], whose
/// listener is the code under test), with the repositories scripted the same
/// way test/features/auth/bloc/auth_bloc_test.dart does: no gRPC channel is
/// ever reached.
class _ScriptedAuthRepository extends AuthRepository {
  _ScriptedAuthRepository(
    super.prefs,
    super.client,
    super.interceptor,
  );

  @override
  Future<DeviceSession?> getStoredSession() async => null;

  @override
  Future<List<LocalProfile>> getLocalProfiles() async => const [];

  @override
  Future<void> logout() async {}
}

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

RemoteTarget _tv() => RemoteTarget(
      deviceId: 'tv-of-the-previous-session',
      label: 'Living',
      state: RemotePlayerState(
        pluginId: 'plugin',
        mediaId: 'media-1',
        title: 'Un film',
        phase: RemotePlayerState_Phase.PLAYING,
        position: 0,
        duration: 3600,
      ),
    );

/// Enough pumping to drain the bloc's async handlers and the router's
/// navigation. The splash's own floor (`AuthBloc.minSplashDuration`, 2 s) has
/// to expire before the bootstrap resolves, and the fake clock only moves
/// with `pump()`.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 1000));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late AuthInterceptor interceptor;
  late AuthBloc auth;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    interceptor = AuthInterceptor();
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    // AuthBloc._resetHomePrefetchBlocs (logout / switch profile) calls
    // getIt.resetLazySingleton on both — lazy, as in production's
    // injection.dart — and _lockActiveProfile reads MediaRepository off getIt.
    final media = _EmptyMediaRepository(prefs, interceptor);
    getIt.registerSingleton<MediaRepository>(media);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(media),
        dispose: (b) => b.close());
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(media),
        dispose: (b) => b.close());
  });

  tearDown(() async {
    RemoteCast.instance.target.value = null;
    RemoteCast.instance.pending = null;
    await getIt.reset();
    await auth.close();
  });

  /// Builds and mounts the app. The bloc is created here, inside the test
  /// body, not in `setUp`: its stream handlers bind to the zone that
  /// subscribes them, and a `setUp` bloc sits outside testWidgets'
  /// fake-async zone — its splash floor would then wait on the real clock,
  /// which pumping never advances.
  Future<void> mountApp(WidgetTester tester) async {
    auth = AuthBloc(_ScriptedAuthRepository(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
      interceptor,
    ));
    getIt.registerSingleton<AuthBloc>(auth);
    await tester.pumpWidget(const PileusMobileApp());
    // Whatever route the (global) mobileRouter is on, the root listener is
    // live from here: no assertion on the bootstrap state, which a previous
    // test's navigation would have moved past.
    await _settle(tester);
  }

  testWidgets(
      'logging out drops the TV chosen with "Guarda su TV" — the phone\'s '
      'next launch plays locally again instead of going to the old TV',
      (tester) async {
    await mountApp(tester);

    // The previous session switched "Guarda su TV" on.
    RemoteCast.instance.target.value = _tv();

    auth.add(const LogoutEvent());
    await _settle(tester);

    expect(auth.state, isA<DevicePairingRequired>());
    expect(RemoteCast.instance.target.value, isNull,
        reason: 'a TV chosen under one session must not keep hijacking the '
            'phone\'s launches after a logout');
  });

  testWidgets(
      'switching profile drops the TV too — the picker comes back with no '
      'cast target left over from the profile just left', (tester) async {
    await mountApp(tester);

    RemoteCast.instance.target.value = _tv();

    auth.add(const SwitchProfileEvent());
    await _settle(tester);

    expect(auth.state, isA<ProfileSelectionRequired>());
    expect(RemoteCast.instance.target.value, isNull,
        reason: 'the next profile must not inherit the previous one\'s TV');
  });
}
