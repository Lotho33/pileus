import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' hide ClientChannel;
import 'package:grpc/service_api.dart' show CallOptions, ClientChannel;
import 'package:pileus/core/grpc/reconnectable_channel.dart';

class _FakeChannel implements ClientChannel {
  int shutdowns = 0;
  int terminates = 0;

  @override
  Future<void> shutdown() async => shutdowns++;

  @override
  Future<void> terminate() async => terminates++;

  @override
  ClientCall<Q, R> createCall<Q, R>(
          ClientMethod<Q, R> method, Stream<Q> requests, CallOptions options) =>
      throw UnimplementedError();

  @override
  Stream<ConnectionState> get onConnectionStateChanged =>
      const Stream.empty();
}

/// Una chiamata che fallisce subito con [error]: niente rete, il futuro
/// della response stream porta l'errore come farebbe il canale reale.
class _FakeCall implements ClientCall<dynamic, String> {
  _FakeCall(this._error);
  final Object _error;

  @override
  Stream<String> get response => Stream<String>.error(_error);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('ClientCall.${invocation.memberName}');
}

// StaleConnectionInterceptor: solo deadlineExceeded faceva scattare il
// hint — un server cambiato di indirizzo risponde unavailable subito
// (connessione rifiutata, non socket mezzo-aperto), e l'app continuava a
// chiamare l'indirizzo morto senza mai ri-cercare il server
// (reconnectGrpcChannel/_rediscoverIfUnreachable non partivano).
ClientMethod<String, String> _method() => ClientMethod<String, String>(
    '/mycelium.Media/GetCatalog', (_) => const <int>[], (_) => '');

Future<List<String>> _staleReasonsFor(GrpcError error) async {
  final reasons = <String>[];
  final interceptor = StaleConnectionInterceptor(reasons.add);
  final response = interceptor.interceptUnary<String, String>(_method(), 'req',
      CallOptions(), (m, r, o) => ResponseFuture<String>(_FakeCall(error)));
  // L'errore della chiamata stessa arriva comunque al chiamante…
  await expectLater(response, throwsA(isA<GrpcError>()));
  // …e il hint «connessione stantia» arriva alla callback.
  await Future<void>.delayed(Duration.zero);
  return reasons;
}

void main() {
  test('reconnect swaps the channel, drains the old one, then closes it',
      () async {
    final made = <_FakeChannel>[];
    final ch = ReconnectableChannel(() {
      final c = _FakeChannel();
      made.add(c);
      return c;
    }, drainGrace: const Duration(milliseconds: 20));
    expect(made, hasLength(1));

    ch.reconnect('test');
    await Future<void>.delayed(Duration.zero);
    expect(made, hasLength(2));
    expect(made[0].shutdowns, 1);
    expect(made[0].terminates, 0);

    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(made[0].terminates, 1);
    expect(made[1].shutdowns, 0);
  });

  test('back-to-back triggers open only one new connection', () {
    var made = 0;
    final ch = ReconnectableChannel(() {
      made++;
      return _FakeChannel();
    }, drainGrace: Duration.zero);
    ch.reconnect('wake');
    ch.reconnect('resumed');
    ch.reconnect('deadline');
    expect(made, 2);
  });

  test('no reconnect after the channel was shut down', () async {
    var made = 0;
    final ch = ReconnectableChannel(() {
      made++;
      return _FakeChannel();
    });
    await ch.shutdown();
    ch.reconnect('late');
    expect(made, 1);
  });

  test('unavailable marks the connection stale (server moved address)',
      () async {
    final reasons = await _staleReasonsFor(const GrpcError.unavailable());
    expect(reasons, hasLength(1));
    expect(reasons.single, contains('unavailable'));
  });

  test('deadlineExceeded still marks the connection stale', () async {
    final reasons = await _staleReasonsFor(const GrpcError.deadlineExceeded());
    expect(reasons, hasLength(1));
    expect(reasons.single, contains('deadline'));
  });

  test('other errors leave the connection alone', () async {
    final reasons = await _staleReasonsFor(const GrpcError.notFound());
    expect(reasons, isEmpty);
  });
}
