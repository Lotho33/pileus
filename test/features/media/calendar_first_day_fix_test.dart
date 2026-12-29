// Calendario with the remote: back up on the first row, the name of its day
// stayed out of view above it (Android TV emulator, 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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

class _FakeClient implements MediaGrpcClient {
  @override
  Future<CalendarResponse> getCalendar(CalendarRequest request) async =>
      CalendarResponse(entries: [
        for (var i = 1; i <= 20; i++)
          CalendarEntry(
            pluginId: 'p',
            releaseAt: '2026-12-22T00:00:00Z',
            allDay: true,
            item: CatalogItem(id: 'i$i', title: 'Uscita $i'),
          ),
      ]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

  testWidgets('back up on the first row: its day shows again', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
    await tester.pumpAndSettle();
    final top = tester.getTopLeft(find.text('Uscita 1')).dy;
    Future<void> press(LogicalKeyboardKey k, int times) async {
      for (var i = 0; i < times; i++) {
        await tester.sendKeyEvent(k);
        await tester.pumpAndSettle();
      }
    }

    await press(LogicalKeyboardKey.arrowDown, 12);
    expect(find.text('Uscita 13').hitTestable(), findsOneWidget);
    await press(LogicalKeyboardKey.arrowUp, 12);
    expect(tester.getTopLeft(find.text('Uscita 1')).dy, top);
  });
}
