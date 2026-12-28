import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/config/server_config.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/host_resolver.dart' show resolveGrpcHost;
import 'package:shared_preferences/shared_preferences.dart';

// Regression: a candidate that is *not* the saved host wins on the default
// ports (the probe uses ServerPorts.grpc / ServerPorts.http for it), yet the
// persistence block only wrote a port for the saved host or for a UDP reply
// that carried one — so the row kept the previous server's non-default ports
// next to the new host. injection.dart's `_serverMoved` rebuilds every client
// straight from `session.grpcPort` / `session.httpPort`, pointing them at a
// port nobody listens on.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // A paired server's certificate. With one pinned, the mycelium that answers
  // the LAN broadcast (a different server, or the paired one at its old IP)
  // is rejected by both the UDP branch and the candidate probes, so the only
  // thing that can win is the fake below — the race stops depending on what
  // else is on the network.
  final pinned = 'aa' * 32;

  late ServerSocket grpcFake;
  late HttpServer httpFake;

  setUp(() async {
    await getIt.reset();
    // TestWidgetsFlutterBinding answers every HttpClient request with 400,
    // which would make /pileus/info never identify a Mycelium and the fake
    // below never win. This test drives the resolver's real sockets.
    HttpOverrides.global = null;
    grpcFake =
        await ServerSocket.bind(InternetAddress.loopbackIPv4, ServerPorts.grpc);
    grpcFake.listen((socket) => socket.destroy());
    httpFake =
        await HttpServer.bind(InternetAddress.loopbackIPv4, ServerPorts.http);
    httpFake.listen((req) async {
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(
            jsonEncode({'name': 'Mycelium', 'grpc_tls_fingerprint': pinned}));
      await req.response.close();
    });

    // The saved server: a different address, on non-standard ports.
    final session = DeviceSession()
      ..deviceId = 'device-under-test'
      ..grpcHost = '192.0.2.50' // TEST-NET-1: nothing answers there
      ..grpcPort = 50052
      ..httpPort = 8080
      ..tlsFingerprint = pinned;
    SharedPreferences.setMockInitialValues({
      'device_session': jsonEncode(session.toJson()),
    });
    final prefs = await SharedPreferences.getInstance();
    getIt.registerLazySingleton<SharedPreferences>(() => prefs);
  });

  tearDown(() async {
    await grpcFake.close();
    await httpFake.close(force: true);
    await getIt.reset();
  });

  test('a candidate found on the default ports drops the old ports', () async {
    final resolved = await resolveGrpcHost();
    expect(resolved, '127.0.0.1');

    final saved = DeviceSession.readFrom(getIt<SharedPreferences>())!;
    expect(saved.grpcHost, '127.0.0.1');
    // The winning probe only ever proved the default ports for this host.
    expect(saved.grpcPort, ServerPorts.grpc);
    expect(saved.httpPort, ServerPorts.http);
  });
}
