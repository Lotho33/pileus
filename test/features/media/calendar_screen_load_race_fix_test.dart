import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CalendarEntry,
        CalendarRequest,
        CalendarResponse,
        CatalogItem,
        MediaGrpcClient;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/calendar_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every calendar answer stays open until the test completes it, so two
/// `getCalendar` calls can be in flight at once (the TV remote's OK key
/// pressed again while the first answer is still on the way).
class _FakeClient implements MediaGrpcClient {
  /// One per request, in the order they were started.
  final List<Completer<CalendarResponse>> pending = [];
  final List<bool> followedOnly = [];

  @override
  Future<CalendarResponse> getCalendar(CalendarRequest request) {
    followedOnly.add(request.followedOnly);
    final c = Completer<CalendarResponse>();
    pending.add(c);
    return c.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CalendarResponse _answer(String title) => CalendarResponse(entries: [
      CalendarEntry(
        pluginId: 'p',
        releaseAt: '2026-12-22T00:00:00Z',
        allDay: true,
        item: CatalogItem(id: 'i$title', title: title),
      ),
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    getIt.registerSingleton<MediaRepository>(
        MediaRepository(prefs, getIt<AuthInterceptor>()));
  });

  tearDown(() async => getIt.reset());

  testWidgets('the last request started wins, not the last one arrived',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
    await tester.pump(); // the first getCalendar is in flight
    expect(client.followedOnly, [false]);

    // "Solo le mie" while that answer is still open: a second request.
    await tester.tap(find.text('Solo le mie'));
    await tester.pump();
    expect(client.followedOnly, [false, true]);

    // The filtered answer comes back first, then the superseded one.
    client.pending[1].complete(_answer('MIE'));
    await tester.pump();
    client.pending[0].complete(_answer('TUTTI'));
    await tester.pumpAndSettle();

    // The chip is on, so the list on screen must be the filtered one.
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(find.text('MIE'), findsOneWidget);
    expect(find.text('TUTTI'), findsNothing);
  });

  testWidgets('a failed reload is not silent while the list is on screen',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
    await tester.pump();
    client.pending[0].complete(_answer('TUTTI'));
    await tester.pumpAndSettle();
    expect(find.text('TUTTI'), findsOneWidget);

    await tester.tap(find.text('Solo le mie'));
    await tester.pump();
    client.pending[1].completeError(const GrpcError.unavailable());
    await tester.pumpAndSettle();

    // The chip is on and the reload failed: the screen must say so and
    // offer "Riprova", not keep the old list with no message.
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(find.text('Riprova'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('TUTTI'), findsNothing);
    expect(prefs.getBool('calendar.followedOnly:anna'), isTrue);
  });
}
