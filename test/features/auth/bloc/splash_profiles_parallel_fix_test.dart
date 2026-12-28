import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_event.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// On the way to the profile picker the splash used to hold its fixed floor
/// and only then ask the server for the profiles, one wait after the other
/// (3.1-3.6 s on a Mi TV Stick). The request runs during the floor.
class _Repo extends AuthRepository {
  _Repo(super.prefs, super.client, super.interceptor, this.sync);
  final Future<List<LocalProfile>> Function() sync;
  Duration? askedAt;
  final Stopwatch clock = Stopwatch()..start();

  @override
  DeviceSession? peekStoredSession() => null;
  @override
  Future<DeviceSession?> getStoredSession() async => DeviceSession()
    ..isAuthorized = true
    ..deviceJwt = 'jwt-token-xxxxxxxxxx';
  @override
  Future<List<LocalProfile>> getLocalProfiles() async => [_p('locale')];
  @override
  Future<List<LocalProfile>> syncProfilesFromServer() {
    askedAt = clock.elapsed;
    return sync();
  }

  @override
  Future<void> syncRemoteHost() async {}
  @override
  Future<void> refreshToken() async {}
}

LocalProfile _p(String id) => LocalProfile()
  ..profileId = id
  ..profileName = id;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final wasLow = lowPowerUi;
  tearDown(() => lowPowerUi = wasLow);

  Future<(_Repo, ProfileSelectionRequired, Duration)> boot(
      Future<List<LocalProfile>> Function() sync) async {
    SharedPreferences.setMockInitialValues({});
    final it = AuthInterceptor();
    final repo = _Repo(await SharedPreferences.getInstance(),
        AuthGrpcClient(ClientChannel('localhost', port: 0), it), it, sync);
    final bloc = AuthBloc(repo);
    addTearDown(bloc.close);
    final next =
        bloc.stream.firstWhere((s) => s is ProfileSelectionRequired);
    bloc.add(const AppStartedEvent());
    final s = await next as ProfileSelectionRequired;
    return (repo, s, repo.clock.elapsed);
  }

  test('the profiles are asked for during the splash, not after it', () async {
    lowPowerUi = false;
    final (repo, state, total) = await boot(() => Future.delayed(
        const Duration(milliseconds: 900), () => [_p('server')]));
    expect(repo.askedAt! < const Duration(milliseconds: 500), isTrue,
        reason: 'asked at ${repo.askedAt}');
    expect(state.profiles.single.profileId, 'server');
    expect(total >= AuthBloc.minSplashDuration, isTrue);
    expect(total < const Duration(milliseconds: 2700), isTrue,
        reason: 'the picker came after $total');
  });

  test('with no motion the splash is the short one', () async {
    lowPowerUi = true;
    final (_, _, total) = await boot(() async => [_p('server')]);
    expect(total >= AuthBloc.warmSplashDuration, isTrue);
    expect(total < const Duration(milliseconds: 1700), isTrue,
        reason: 'the picker came after $total');
  });

  test('a server that fails during the splash leaves the local list', () async {
    lowPowerUi = true;
    final (_, state, _) = await boot(() async => throw StateError('giù'));
    expect(state.profiles.single.profileId, 'locale');
  });
}
