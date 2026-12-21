import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/di/injection.dart'
    show
        getIt,
        grpcHostResolver,
        grpcPortProbe,
        lastRediscoverCheck,
        rebuildGrpcClients,
        rediscoverMinInterval,
        reconnectGrpcChannel;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Regression: ReconnectableChannel rebuilds the channel from the factory
// captured at configureDependencies time, so every trigger (resume, wake, a
// timed-out call) re-dialed the SAME host. Once that host went away mid
// session — phone leaving home Wi-Fi, Tailscale dropped from the notification
// shade — nothing ever recovered without an app restart, because no code path
// re-resolved the host again. reconnectGrpcChannel must now probe the saved
// server's gRPC port and, when it doesn't answer, re-resolve and switch over
// through the existing server-move path.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The real probe/resolver do network I/O; every test swaps them and puts
  // them back so the file doesn't leak fakes into anything else.
  final realProbe = grpcPortProbe;
  final realResolver = grpcHostResolver;

  late SharedPreferences prefs;

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    getIt.registerLazySingleton<SharedPreferences>(() => prefs);
    getIt.registerLazySingleton<AuthInterceptor>(() => AuthInterceptor());
    // No 30 s bound inside a single test — each test wants its own check to
    // run; the throttle itself has a test of its own below.
    rediscoverMinInterval = Duration.zero;
    lastRediscoverCheck = null;
  });

  tearDown(() async {
    grpcPortProbe = realProbe;
    grpcHostResolver = realResolver;
    rediscoverMinInterval = const Duration(seconds: 30);
    await getIt.reset();
  });

  Future<void> saveSession(String host, {int? grpcPort}) async {
    await DeviceSession.writeTo(
        prefs,
        DeviceSession()
          ..grpcHost = host
          ..grpcPort = grpcPort);
  }

  /// The check runs unawaited behind reconnectGrpcChannel: poll for its
  /// effect instead of sleeping a fixed amount.
  Future<bool> settlesWithin(Duration within, bool Function() cond) async {
    final deadline = DateTime.now().add(within);
    while (DateTime.now().isBefore(deadline)) {
      if (cond()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return cond();
  }

  test('an unreachable saved host is re-resolved and the clients follow',
      () async {
    final probed = <String>[];
    final resolved = <String>[];
    grpcPortProbe = (host, port) async {
      probed.add('$host:$port');
      return false; // the phone is on 4G: 192.168.1.50 is not routable
    };
    grpcHostResolver = () async {
      resolved.add('resolve');
      return '10.0.0.99';
    };
    await saveSession('192.168.1.50', grpcPort: 51900);
    await rebuildGrpcClients('192.168.1.50', grpcPort: 51900);
    expect(getIt<AuthInterceptor>().httpHost, '192.168.1.50');

    reconnectGrpcChannel('resumed');

    expect(
        await settlesWithin(const Duration(seconds: 2),
            () => getIt<AuthInterceptor>().httpHost == '10.0.0.99'),
        isTrue,
        reason: 'the app must move off the dead host without a restart');
    expect(probed, ['192.168.1.50:51900'],
        reason: 'the probe must use the port the server actually learned');
    expect(resolved, ['resolve']);
  });

  test('a saved host that still answers is left alone', () async {
    final probed = <String>[];
    var resolutions = 0;
    grpcPortProbe = (host, port) async {
      probed.add('$host:$port');
      return true;
    };
    grpcHostResolver = () async {
      resolutions++;
      return '10.0.0.99';
    };
    await saveSession('192.168.1.50', grpcPort: 51900);
    await rebuildGrpcClients('192.168.1.50', grpcPort: 51900);

    reconnectGrpcChannel('resumed');

    expect(
        await settlesWithin(
            const Duration(seconds: 1), () => probed.isNotEmpty),
        isTrue);
    expect(probed, ['192.168.1.50:51900']);
    expect(resolutions, 0, reason: 'a reachable server needs no re-resolution');
    expect(getIt<AuthInterceptor>().httpHost, '192.168.1.50');
  });

  test('a saved hostname is never probed nor re-resolved', () async {
    var probed = false;
    var resolutions = 0;
    grpcPortProbe = (host, port) async {
      probed = true;
      return false;
    };
    grpcHostResolver = () async {
      resolutions++;
      return '10.0.0.99';
    };
    await saveSession('myserver.ts.net');
    await rebuildGrpcClients('myserver.ts.net');

    reconnectGrpcChannel('woke after 120s');

    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(probed, isFalse,
        reason: 'a name has no other address to move to — leave it alone');
    expect(resolutions, 0);
    expect(getIt<AuthInterceptor>().httpHost, 'myserver.ts.net');
  });

  test('the check runs at most once per rediscoverMinInterval', () async {
    var probes = 0;
    var resolutions = 0;
    grpcPortProbe = (host, port) async {
      probes++;
      return false;
    };
    grpcHostResolver = () async {
      resolutions++;
      return '10.0.0.99';
    };
    rediscoverMinInterval = const Duration(minutes: 5);
    await saveSession('192.168.1.50', grpcPort: 51900);
    await rebuildGrpcClients('192.168.1.50', grpcPort: 51900);

    reconnectGrpcChannel('resumed');
    reconnectGrpcChannel('deadline /pileus.Media/GetHome');
    reconnectGrpcChannel('woke after 300s');

    expect(
        await settlesWithin(const Duration(seconds: 2), () => resolutions == 1),
        isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(probes, 1);
    expect(resolutions, 1,
        reason:
            'a burst of failed calls must not run the ~3 s race repeatedly');
  });
}
