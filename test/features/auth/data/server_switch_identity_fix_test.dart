import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_event.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A device already paired to server A ("192.168.1.10"), then pointed at
/// server B ("10.0.0.9") through the discovery screen's `useServer`/
/// `connectLanServer` path — which reaches [AuthRepository.saveHostInfo]
/// directly, never through AuthBloc's `ChangeServerEvent`/`forgetServer`.
/// The old server's pairing must not survive that switch.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late AuthInterceptor interceptor;

  DeviceSession serverA() => DeviceSession()
    ..deviceId = 'device-of-this-installation'
    ..deviceJwt = 'JWT-del-SERVER-A'
    ..expiresAtTimestamp = 9999999999
    ..isAuthorized = true
    ..lastActiveProfileId = 'p1'
    ..grpcHost = '192.168.1.10'
    ..tlsFingerprint = 'fingerprint-A'
    ..grpcPort = 50051
    ..httpPort = 8000
    ..vpnHost = '100.101.102.103';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    interceptor = AuthInterceptor();
    getIt.registerSingleton<AuthInterceptor>(interceptor);
  });

  tearDown(() async {
    await getIt.reset();
  });

  AuthRepository buildRepo() => AuthRepository(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
      interceptor);

  group('AuthRepository.saveHostInfo — server switch identity', () {
    test(
        'pointing the app at a DIFFERENT server drops the old server\'s '
        'pairing (JWT/expiry/authorized/remembered profile/tailnet host) '
        'while keeping the installation\'s device_id', () async {
      await DeviceSession.writeTo(prefs, serverA());
      // What useServer()/connectLanServer()/connectToRemoteServer() do for
      // the server the user just typed or the scan just found.
      await buildRepo()
          .saveHostInfo('10.0.0.9', 'fingerprint-B', grpcPort: 50052);

      final after = DeviceSession.readFrom(prefs)!;
      expect(after.grpcHost, '10.0.0.9');
      expect(after.tlsFingerprint, 'fingerprint-B');
      expect(after.deviceJwt, isEmpty,
          reason: 'server A\'s JWT must never be sent to server B');
      expect(after.isAuthorized, isFalse);
      expect(after.expiresAtTimestamp, 0);
      expect(after.lastActiveProfileId, isNull);
      expect(after.vpnHost, isNull,
          reason: 'A\'s tailnet address is A\'s, not the new server\'s');
      expect(after.deviceId, 'device-of-this-installation',
          reason: 'identifies the installation, not the server');
    });

    test(
        'the in-memory interceptor loses the old server\'s credentials too '
        '— the running session must not keep calling B with A\'s JWT',
        () async {
      await DeviceSession.writeTo(prefs, serverA());
      interceptor.setCredentials('JWT-del-SERVER-A', 'p1');

      await buildRepo().saveHostInfo('10.0.0.9', 'fingerprint-B');

      expect(interceptor.jwt, isNull);
      expect(interceptor.profileId, isNull);
    });

    test(
        're-saving the SAME server (web\'s routine same-origin auto-confirm, '
        'a re-scan that finds the host again) keeps the session', () async {
      await DeviceSession.writeTo(prefs, serverA());

      await buildRepo()
          .saveHostInfo('192.168.1.10', 'fingerprint-A', grpcPort: 50051);

      final after = DeviceSession.readFrom(prefs)!;
      expect(after.deviceJwt, 'JWT-del-SERVER-A');
      expect(after.isAuthorized, isTrue);
      expect(after.lastActiveProfileId, 'p1');
      expect(after.vpnHost, '100.101.102.103');
      expect(interceptor.jwt, isNull,
          reason: 'untouched: no server switch happened');
    });
  });

  group('AuthRepository.saveHostInfo — same server, other address', () {
    test('a new LAN address (DHCP) keeps the pairing', () async {
      await DeviceSession.writeTo(prefs, serverA());
      interceptor.setCredentials('JWT-del-SERVER-A', 'p1');

      await buildRepo()
          .saveHostInfo('192.168.1.77', 'FINGERPRINT-a', grpcPort: 50051);

      final after = DeviceSession.readFrom(prefs)!;
      expect(after.grpcHost, '192.168.1.77');
      expect(after.deviceJwt, 'JWT-del-SERVER-A');
      expect(after.isAuthorized, isTrue);
      expect(after.lastActiveProfileId, 'p1');
      expect(interceptor.jwt, 'JWT-del-SERVER-A');
    });

    test('LAN → remote → LAN keeps it too, and remote pins nothing', () async {
      await DeviceSession.writeTo(prefs, serverA());
      final repo = buildRepo();

      await repo.saveHostInfo('casa.example.org', null,
          remote: true, remotePort: 443, serverIdentity: 'fingerprint-A');
      final away = DeviceSession.readFrom(prefs)!;
      expect(away.isAuthorized, isTrue);
      expect(away.tlsFingerprint, isNull);

      await repo.saveHostInfo('192.168.1.10', 'fingerprint-A');
      expect(DeviceSession.readFrom(prefs)!.deviceJwt, 'JWT-del-SERVER-A');
    });

    test('a remote server that is another one still drops it', () async {
      await DeviceSession.writeTo(prefs, serverA());
      await buildRepo().saveHostInfo('altro.example.org', null,
          remote: true, remotePort: 443, serverIdentity: 'fingerprint-B');
      expect(DeviceSession.readFrom(prefs)!.deviceJwt, isEmpty);
    });

    test('a remote server that announces nothing still drops it', () async {
      await DeviceSession.writeTo(prefs, serverA());
      await buildRepo().saveHostInfo('altro.example.org', null,
          remote: true, remotePort: 443);
      expect(DeviceSession.readFrom(prefs)!.deviceJwt, isEmpty);
    });
  });

  group('AuthBloc._onAppStarted after a switch to server B', () {
    test(
        'asks for pairing instead of auto-entering /home with server A\'s '
        'identity', () async {
      await DeviceSession.writeTo(prefs, serverA());
      interceptor.setCredentials('JWT-del-SERVER-A', 'p1');
      final repo = buildRepo();
      await repo.saveHostInfo('10.0.0.9', 'fingerprint-B', grpcPort: 50052);

      final bloc = AuthBloc(repo);
      addTearDown(bloc.close);
      bloc.add(const AppStartedEvent(splashFloor: false));
      final state = await bloc.stream.firstWhere((s) =>
          s is AuthenticatedState ||
          s is DevicePairingRequired ||
          s is ProfileSelectionRequired ||
          s is ServerDiscoveryRequired);

      expect(state, isA<DevicePairingRequired>());
      expect(interceptor.jwt, isNull);
    });
  });
}
