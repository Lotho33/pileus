import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/remote_server_connect.dart';
import 'package:pileus/core/grpc/server_address.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Regression test for the http:// remote-mode hole: parseServerAddressInput
// accepts an explicit `http://` (keeps scheme 'http', and remoteBaseUrl
// probes over http), but the saved session never carries the scheme and
// every downstream consumer hardcodes https — createGrpcChannel's remote
// branch, AuthInterceptor's x-http-scheme/x-http-host, host_resolver. So the
// probe used to "succeed" against a plaintext server, save the session, and
// then leave every RPC doing a TLS handshake against a plaintext port,
// unrecoverably. connectToRemoteServer must reject http:// before it probes
// or saves anything.
void main() {
  late HttpServer server;
  late int port;
  late int probeHits;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    // The DI the un-fixed path needs to run to completion: the real
    // AuthRepository + interceptor (same "real instance, no mock" pattern
    // as auth_repository_test.dart) over mock prefs, so the session write
    // lands in memory.
    getIt.registerSingleton<SharedPreferences>(prefs);
    final interceptor = AuthInterceptor();
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    getIt.registerSingleton<AuthRepository>(AuthRepository(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
      interceptor,
    ));

    probeHits = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    // A real plain-HTTP server answering /pileus/info exactly like mycelium
    // does — the probe in connectToRemoteServer succeeds against it, which
    // is the point: the rejection must happen before the probe.
    server.listen((request) async {
      probeHits++;
      await request.drain<void>();
      if (request.uri.path == '/pileus/info') {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'name': 'Mycelium'}));
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await getIt.reset();
  });

  test('explicit http:// is rejected before the probe, with no session saved',
      () async {
    final result = await connectToRemoteServer(
        parseServerAddressInput('http://127.0.0.1:$port'));

    expect(result.ok, isFalse);
    expect(result.error, contains('https://'));
    expect(probeHits, 0);
    expect(DeviceSession.readFrom(prefs)?.grpcHost, isNull);
  });
}
