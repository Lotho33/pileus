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
/// `getCalendar` calls can be in flight at once.
class _FakeClient implements MediaGrpcClient {
  /// One per request, in the order they were started.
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

    // The phone's tab chosen again while that answer is still open.
    await tester.pumpWidget(const MaterialApp(home: CalendarScreen(reload: 1)));
    await tester.pump();
    expect(client.pending, hasLength(2));

    client.pending[1].complete(_answer('NUOVA'));
    await tester.pump();
    client.pending[0].complete(_answer('VECCHIA'));
    await tester.pumpAndSettle();

    expect(find.text('NUOVA'), findsOneWidget);
    expect(find.text('VECCHIA'), findsNothing);
  });

  testWidgets('a failed reload is not silent while the list is on screen',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
    await tester.pump();
    client.pending[0].complete(_answer('TUTTI'));
    await tester.pumpAndSettle();
    expect(find.text('TUTTI'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: CalendarScreen(reload: 1)));
    await tester.pump();
    client.pending[1].completeError(const GrpcError.unavailable());
    await tester.pumpAndSettle();

    // The list is the right one, only older: kept, and said.
    expect(find.text('TUTTI'), findsOneWidget);
    expect(find.textContaining('Elenco non aggiornato'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // Nothing to show under the filter: the failure, not "Nessuna uscita".
    await tester.tap(find.text('Solo le mie'));
    await tester.pumpAndSettle();
    expect(find.text('Riprova'), findsOneWidget);
    expect(find.textContaining('Nessuna uscita'), findsNothing);
  });
}
