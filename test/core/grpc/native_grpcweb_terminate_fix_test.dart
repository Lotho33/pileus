import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:pileus/core/grpc/generated/auth.pb.dart';
import 'package:pileus/core/grpc/native_grpcweb_channel.dart';

final _method = ClientMethod<AuthorizeDeviceRequest, AuthorizeDeviceResponse>(
  '/mycelium.AuthService/AuthorizeDevice',
  (AuthorizeDeviceRequest r) => r.writeToBuffer(),
  (List<int> bytes) => AuthorizeDeviceResponse.fromBuffer(bytes),
);

/// One accepted connection from the silent server, plus whether the client
/// side ever closed it. [clientClosed] is set from the socket's read-side
/// onDone/onError — i.e. when the peer sends FIN/RST — which is exactly what
/// `HttpClientRequest.abort()` (via `_HttpClientConnection.destroy()`) does
/// and what a leaked pending request never does.
class _Conn {
  bool clientClosed = false;
  late final Socket socket;
}

/// Raw TCP server that accepts connections and never answers — the
/// slow-tunnel/standby shape the socket-leak report describes. Unlike
/// HttpServer, it never touches request/response lifetimes, so the only way
/// a socket closes is the client actively aborting it.
Future<({ServerSocket server, List<_Conn> conns})> _startSilentServer() async {
  final conns = <_Conn>[];
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((socket) {
    final conn = _Conn()..socket = socket;
    conns.add(conn);
    socket.listen(
      (_) {},
      onDone: () => conn.clientClosed = true,
      onError: (_) => conn.clientClosed = true,
      cancelOnError: true,
    );
  });
  return (server: server, conns: conns);
}

Future<void> _teardown(NativeGrpcWebClientChannel channel,
    ({ServerSocket server, List<_Conn> conns}) harness) async {
  await channel.terminate();
  await harness.server.close();
  for (final conn in harness.conns) {
    conn.socket.destroy();
  }
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  test(
      'an RPC that times out aborts its pending HTTP request instead of '
      'leaking the socket for the life of the process', () async {
    final harness = await _startSilentServer();
    final channel =
        NativeGrpcWebClientChannel('http://127.0.0.1:${harness.server.port}');
    addTearDown(() => _teardown(channel, harness));

    const calls = 3;
    final futures = List.generate(
      calls,
      (_) => channel
          .createCall(
            _method,
            Stream.value(AuthorizeDeviceRequest(deviceId: 'd1', pinHash: 'X')),
            CallOptions(timeout: const Duration(milliseconds: 300)),
          )
          .response
          .toList(),
    );

    for (final future in futures) {
      await expectLater(
        future,
        throwsA(isA<GrpcError>()
            .having((e) => e.code, 'code', StatusCode.deadlineExceeded)),
      );
    }

    // Each timed-out call left its HttpClientRequest pending on a socket the
    // server never answers; terminate() must abort it, closing all sockets.
    await _waitUntil(() => harness.conns.every((c) => c.clientClosed));
    expect(harness.conns, hasLength(calls));
    expect(harness.conns.where((c) => c.clientClosed), hasLength(calls));
  });

  // Positive control: proves this harness really observes socket closure —
  // channel.terminate() (HttpClient.close(force: true)) has always closed
  // pending sockets, so if this passes while the test above fails, the
  // harness is sound and the leak is in the per-stream terminate() path.
  test('control: channel.terminate() closes pending sockets', () async {
    final harness = await _startSilentServer();
    final channel =
        NativeGrpcWebClientChannel('http://127.0.0.1:${harness.server.port}');
    addTearDown(() => _teardown(channel, harness));

    // Created but never listened to: the request is still sent and reaches
    // the server, which is all the control needs.
    channel.createCall(
      _method,
      Stream.value(AuthorizeDeviceRequest(deviceId: 'd1', pinHash: 'X')),
      CallOptions(timeout: const Duration(seconds: 30)),
    );
    // Let the request actually reach the server (TCP connect + write) before
    // tearing the client down, so there is a pending socket to close.
    await _waitUntil(() => harness.conns.isNotEmpty);
    expect(harness.conns, hasLength(1));

    await channel.terminate();
    await _waitUntil(() => harness.conns.every((c) => c.clientClosed));
    expect(harness.conns.where((c) => c.clientClosed), hasLength(1));
  });
}
