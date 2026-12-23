import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// Prefixed: package:grpc also exports a ConnectionState that collides with
// the one from package:flutter/widgets.
import 'package:grpc/grpc.dart' as grpc
    show ClientCall, ConnectionState, GrpcError;
import 'package:grpc/service_api.dart'
    show CallOptions, ClientChannel, ClientMethod;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CalendarRequest, CalendarResponse, MediaGrpcClient;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/calendar_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the calendar call actually asks the transport for: the method and the
/// deadline, so a test can compare it with the server's own budget.
class _RecordingChannel implements ClientChannel {
  final List<String> paths = [];
  final List<Duration?> timeouts = [];

  @override
  grpc.ClientCall<Q, R> createCall<Q, R>(
      ClientMethod<Q, R> method, Stream<Q> requests, CallOptions options) {
    paths.add(method.path);
    timeouts.add(options.timeout);
    return _AnswerlessCall<Q, R>(method, requests);
  }

  @override
  Stream<grpc.ConnectionState> get onConnectionStateChanged =>
      const Stream.empty();

  @override
  Future<void> shutdown() async {}

  @override
  Future<void> terminate() async {}
}

/// A [ClientCall] that answers nothing and, above all, starts no deadline
/// timer: these tests only read the deadline the client asked for, they never
/// let it expire.
class _AnswerlessCall<Q, R> extends grpc.ClientCall<Q, R> {
  _AnswerlessCall(ClientMethod<Q, R> method, Stream<Q> requests)
      : super(method, requests, CallOptions());

  @override
  Stream<R> get response => const Stream.empty();
}

/// Every calendar answer stays open until the test decides its fate.
class _FakeClient implements MediaGrpcClient {
  final List<Completer<CalendarResponse>> pending = [];

  @override
  Future<CalendarResponse> getCalendar(CalendarRequest request) {
    final c = Completer<CalendarResponse>();
    pending.add(c);
    return c.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the calendar deadline', () {
    test('outlasts what a single plugin may legitimately take', () async {
      final channel = _RecordingChannel();
      final client = MediaGrpcClient(
          channel, AuthInterceptor()..setCredentials('jwt', 'anna'));

      // GetCalendar fans out to every plugin and the server answers when the
      // slowest one is done: it allows 30s per plugin, so a client that gives
      // up before that throws away an answer that was one step away (and,
      // since a plugin call can't be cancelled, leaves the server running it
      // anyway — the reasoning behind _readRpcTimeout in media_client.dart).
      await client
          .getCalendar(CalendarRequest())
          .catchError((_) => CalendarResponse());

      expect(channel.paths, ['/mycelium.MediaPipeline/GetCalendar']);
      expect(
        channel.timeouts.single,
        isNotNull,
        reason: 'the calendar call must carry a deadline',
      );
      expect(
        channel.timeouts.single!,
        greaterThan(const Duration(seconds: 30)),
        reason: 'the client must wait past the server\'s own per-plugin limit',
      );
    });
  });

  group('the calendar screen', () {
    late _FakeClient client;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      client = _FakeClient();
      getIt.registerSingleton<SharedPreferences>(prefs);
      getIt.registerSingleton<MediaGrpcClient>(client);
      getIt.registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'anna'));
      getIt.registerSingleton<MediaRepository>(
          MediaRepository(prefs, getIt<AuthInterceptor>()));
    });

    tearDown(() async => getIt.reset());

    testWidgets('a call that gave up says so in Italian, not in grpc-dart\'s',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
      await tester.pump();

      // The exact error package:grpc produces when the client's own deadline
      // expires (ClientCall._onTimedOut) — its message was never written by
      // the server for display, unlike a FAILED_PRECONDITION's.
      client.pending.single.completeError(
          const grpc.GrpcError.deadlineExceeded('Deadline exceeded'));
      await tester.pumpAndSettle();

      expect(find.text('Deadline exceeded'), findsNothing);
      expect(find.text('Il server non ha risposto in tempo.'), findsOneWidget);
      expect(find.text('Riprova'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('a server message is still shown verbatim', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
      await tester.pump();

      client.pending.single.completeError(
          const grpc.GrpcError.failedPrecondition('plugin occupato'));
      await tester.pumpAndSettle();

      expect(find.text('plugin occupato'), findsOneWidget);
      expect(find.text('Il server non ha risposto in tempo.'), findsNothing);
    });
  });
}
