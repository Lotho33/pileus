import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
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

/// Records every `getCalendar` with the filter it asked with.
class _FakeClient implements MediaGrpcClient {
  /// One per request, in the order they were started.
  final List<Completer<CalendarResponse>> pending = [];
  final List<bool> followedOnly = [];

  /// How many were asked without the filter (the "every plugin" one).
  int get unfiltered => followedOnly.where((f) => !f).length;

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

Future<void> boot({bool followedOnly = false}) async {
  SharedPreferences.setMockInitialValues({
    // "Solo le mie" already saved for the profile: the screen opens on it.
    if (followedOnly) 'calendar.followedOnly:anna': true,
  });
  final prefs = await SharedPreferences.getInstance();
  final interceptor = AuthInterceptor()..setCredentials('jwt', 'anna');
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerSingleton<AuthInterceptor>(interceptor);
  getIt.registerSingleton<MediaRepository>(MediaRepository(prefs, interceptor));
}

/// No pumpAndSettle: the loading spinner animates forever, so it would never
/// end. A few pumps are enough for the awaits and the chained request.
Future<void> pumps(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;

  setUp(() async {
    client = _FakeClient();
    getIt.registerSingleton<MediaGrpcClient>(client);
  });

  tearDown(() async => getIt.reset());

  testWidgets('a calendar opened on "Solo le mie" asks the whole calendar once',
      (tester) async {
    await boot(followedOnly: true);
    // The mobile shell re-keys the screen on every visit to the tab
    // (mobile_shell.dart: `key: ValueKey(_calendarVisits)`), so each visit
    // gets a State that starts empty.
    await tester
        .pumpWidget(const MaterialApp(home: CalendarScreen(key: ValueKey(1))));
    await pumps(tester);
    expect(client.followedOnly, [true]);

    client.pending[0].complete(_answer('MIE'));
    await pumps(tester);
    // The unfiltered call that fills the plugin choice.
    expect(client.followedOnly, [true, false]);
    expect(client.unfiltered, 1);
    client.pending[1].complete(_answer('TUTTI'));
    await pumps(tester);

    // Back on Home and again on the calendar: a new State.
    await tester
        .pumpWidget(const MaterialApp(home: CalendarScreen(key: ValueKey(2))));
    await pumps(tester);
    expect(client.followedOnly, [true, false, true]);

    client.pending[2].complete(_answer('MIE2'));
    await pumps(tester);

    expect(client.followedOnly, [true, false, true],
        reason: 'the "every plugin" GetCalendar is asked again on every '
            'visit: the once-guard lives in the State the shell throws away');
  });

  testWidgets('without "Solo le mie" no unfiltered call is made',
      (tester) async {
    await boot();

    await tester
        .pumpWidget(const MaterialApp(home: CalendarScreen(key: ValueKey(1))));
    await pumps(tester);
    expect(client.followedOnly, [false]);

    client.pending[0].complete(_answer('TUTTI'));
    await pumps(tester);
    // One call, and no second one behind it.
    expect(client.followedOnly, [false]);
  });
}
