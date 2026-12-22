import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CalendarRequest, CalendarResponse, MediaGrpcClient, StreamsResponse;
import 'package:pileus/core/grpc/grpc_errors.dart' show grpcMessage;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/calendar_screen.dart';
import 'package:pileus/features/player/bloc/playback_bloc.dart';
import 'package:pileus/features/player/bloc/playback_event.dart';
import 'package:pileus/features/player/bloc/playback_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The two raw-English families that reach the screen when the server is off
/// or hung: `package:grpc` builds the UNAVAILABLE text itself on the client
/// ("Error connecting: SocketException: …", see grpc's client/call.dart), and
/// a resolve that never answers raises `dart:async`'s TimeoutException.
const transportError = GrpcError.unavailable(
    'Error connecting: SocketException: Connection refused '
    '(OS Error: Connection refused, errno = 111)');
const deadlineError = GrpcError.deadlineExceeded('Deadline exceeded');
final timeoutError = TimeoutException('TimeoutException after '
    '0:00:30.000000: Future not completed');

/// A [MediaRepository] whose `getStreams` always fails — the `_onInitialize`
/// path of [PlaybackBloc], which has no retry loop, so the message the user
/// ends up reading is produced immediately.
class _FailingStreamsRepository extends MediaRepository {
  _FailingStreamsRepository(
      this._error, SharedPreferences prefs, AuthInterceptor interceptor)
      : super(prefs, interceptor);

  final Object _error;

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) =>
      Future.error(_error);
}

/// Same shape as the calendar's own load-race test: the calendar request
/// fails with a transport error instead of answering.
class _FailingCalendarClient implements MediaGrpcClient {
  @override
  Future<CalendarResponse> getCalendar(CalendarRequest request) =>
      Future.error(transportError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('grpcMessage — transport failures', () {
    test(
        'UNAVAILABLE (a dead/unreachable server) is Italian, not the raw '
        '"Error connecting: SocketException…" text grpc-dart builds', () {
      final msg = grpcMessage(transportError);
      expect(msg.contains('SocketException'), isFalse);
      expect(msg.contains('Error connecting'), isFalse);
      expect(msg.contains('GrpcError'), isFalse);
      expect(msg, contains('server'));
    });

    test('DEADLINE_EXCEEDED is Italian, not "Deadline exceeded"', () {
      final msg = grpcMessage(deadlineError);
      expect(msg.contains('Deadline exceeded'), isFalse);
      expect(msg, contains('server'));
    });

    test(
        'a resolve timeout is Italian, not '
        '"TimeoutException after 0:00:30.000000: Future not completed"', () {
      final msg = grpcMessage(timeoutError);
      expect(msg.contains('TimeoutException'), isFalse);
      expect(msg.contains('Future not completed'), isFalse);
      expect(msg, contains('server'));
    });

    test(
        'a server-written message is still shown verbatim (the server writes '
        'those for the user)', () {
      const e = GrpcError.custom(
        StatusCode.failedPrecondition,
        'questo plugin richiede un abbonamento attivo',
      );
      expect(grpcMessage(e), 'questo plugin richiede un abbonamento attivo');
    });
  });

  test(
      'PlaybackFailed from a dead server carries the Italian message, not '
      'the raw transport text (player error overlay)', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo =
        _FailingStreamsRepository(transportError, prefs, AuthInterceptor());
    final bloc = PlaybackBloc(repo);
    addTearDown(bloc.close);

    bloc.add(const InitializeVideoEvent(pluginId: 'p1', mediaId: 'm1'));
    final failed = await bloc.stream.firstWhere((s) => s is PlaybackFailed)
        as PlaybackFailed;

    expect(failed.errorMessage.contains('SocketException'), isFalse);
    expect(failed.errorMessage.contains('Error connecting'), isFalse);
    expect(failed.errorMessage, contains('server'));
  });

  testWidgets('CalendarScreen shows the Italian message for a dead server',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<MediaGrpcClient>(_FailingCalendarClient());
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    getIt.registerSingleton<MediaRepository>(
        MediaRepository(prefs, getIt<AuthInterceptor>()));
    addTearDown(() async => getIt.reset());

    await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
    await tester.pumpAndSettle();

    expect(find.textContaining('SocketException'), findsNothing);
    expect(find.textContaining('Error connecting'), findsNothing);
    // Still offers the retry — only the wording changed.
    expect(find.text('Riprova'), findsOneWidget);
    expect(find.textContaining('server'), findsOneWidget);
  });
}
