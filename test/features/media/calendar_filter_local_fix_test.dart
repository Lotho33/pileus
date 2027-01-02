// Regression: «Solo le mie» asked GetCalendar again, and until the answer the
// page showed the other filter's list under this filter's words: with nothing
// coming out, two different messages one after the other. The whole calendar is
// asked once, the filter is here, and the last answer is there on coming back.
import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:pileus/features/media/presentation/calendar_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeClient implements MediaGrpcClient {
  final pending = <Completer<CalendarResponse>>[];
  final requests = <CalendarRequest>[];
  final list = <MyListItem>[];

  @override
  Future<CalendarResponse> getCalendar(CalendarRequest request) {
    requests.add(request);
    pending.add(Completer());
    return pending.last.future;
  }

  @override
  Future<MyListResponse> getMyList(MyListRequest request) async =>
      MyListResponse(items: list);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// La mia lista's writes, answered when the test says.
class _Repo extends MediaRepository {
  _Repo(super.prefs, super.interceptor);
  // Made in the call: one from setUp is outside the test's clock.
  late Completer<void> write;

  @override
  Future<void> setInMyList(MyListItem item, {required bool inList}) =>
      (write = Completer()).future;
}

CalendarEntry _entry(String series, {bool followed = false}) => CalendarEntry(
      pluginId: 'p',
      releaseAt: '2026-12-22T00:00:00Z',
      allDay: true,
      seriesId: series,
      followed: followed,
      item: CatalogItem(id: 'e-$series', title: series, mediaType: 'episode'),
    );

const _mineEmpty = 'Nessuna uscita in arrivo per le serie che segui.';
const _allEmpty = 'Nessuna uscita nei prossimi giorni.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late _Repo repo;
  late AuthInterceptor auth;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    auth = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<MediaGrpcClient>(client)
      ..registerSingleton<AuthInterceptor>(auth)
      ..registerSingleton<MediaRepository>(repo = _Repo(prefs, auth));
    await MyList.instance.refresh();
  });
  tearDown(getIt.reset);

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(const MaterialApp(home: CalendarScreen()));
    await tester.pump();
  }

  Future<void> answer(WidgetTester tester, List<CalendarEntry> e) async {
    client.pending.last.complete(CalendarResponse(entries: e));
    await tester.pumpAndSettle();
  }

  testWidgets('the filter is at once and asks nothing', (tester) async {
    await open(tester);
    await answer(tester, [_entry('Mia', followed: true), _entry('Altra')]);
    expect(find.text('Altra'), findsOneWidget);

    await tester.tap(find.text('Solo le mie'));
    await tester.pump();
    expect(find.text('Mia'), findsOneWidget);
    expect(find.text('Altra'), findsNothing);
    await tester.tap(find.text('Solo le mie'));
    await tester.pump();
    expect(find.text('Altra'), findsOneWidget);

    expect(client.requests, hasLength(1));
    expect(client.requests.single.followedOnly, isFalse);
  });

  testWidgets('nothing of mine: one message, and only with the answer',
      (tester) async {
    await open(tester);
    await tester.tap(find.text('Solo le mie'));
    await tester.pump();
    expect(find.textContaining('Nessuna uscita'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await answer(tester, [_entry('Altra')]);
    expect(find.text(_mineEmpty), findsOneWidget);
    expect(find.text(_allEmpty), findsNothing);
    expect(client.requests, hasLength(1));
  });

  testWidgets('coming back: the last answer at once, a new one under it',
      (tester) async {
    await open(tester);
    await answer(tester, [_entry('Prima')]);

    await open(tester);
    expect(find.text('Prima'), findsOneWidget);
    expect(client.requests, hasLength(2));
    await answer(tester, [_entry('Dopo')]);
    expect(find.text('Dopo'), findsOneWidget);
    expect(find.text('Prima'), findsNothing);
  });

  testWidgets('not another profile\'s, nor yesterday\'s', (tester) async {
    await open(tester);
    await answer(tester, [_entry('Di Anna')]);

    auth.setCredentials('jwt', 'bruno');
    await open(tester);
    expect(find.text('Di Anna'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    auth.setCredentials('jwt', 'anna');
    repo.calendarNow = () => DateTime.now().add(const Duration(days: 1));
    await open(tester);
    expect(find.text('Di Anna'), findsNothing);
    expect(client.requests.last.from, isNot(client.requests.first.from));
  });

  testWidgets('an answer after the profile changed is not the new one\'s',
      (tester) async {
    await open(tester);
    final old = client.pending.last;
    auth.setCredentials('jwt', 'bruno');
    old.complete(CalendarResponse(entries: [_entry('Di Anna')]));
    await tester.pumpAndSettle();
    await open(tester);
    expect(find.text('Di Anna'), findsNothing);
  });

  group('La mia lista', () {
    final item = MyListItem(pluginId: 'p', mediaId: 'X', mediaType: 'series');

    testWidgets('a series added is followed at once, then asked again',
        (tester) async {
      await open(tester);
      await answer(tester, [_entry('X')]);
      await tester.tap(find.text('Solo le mie'));
      await tester.pump();
      expect(find.text(_mineEmpty), findsOneWidget);

      final done = MyList.instance.toggle(item);
      await tester.pump();
      expect(find.text('X'), findsOneWidget);
      expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
      // Not before the server has it: the answer would not know.
      expect(client.requests, hasLength(1));
      repo.write.complete();
      await done;
      await tester.pump();
      expect(client.requests, hasLength(2));
      await answer(tester, [_entry('X', followed: true)]);
      expect(find.text('X'), findsOneWidget);
    });

    testWidgets('refused by the server: no longer followed', (tester) async {
      await open(tester);
      await answer(tester, [_entry('X')]);
      final done = MyList.instance.toggle(item);
      await tester.pump();
      expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
      repo.write.completeError(const GrpcError.unavailable());
      await done;
      await tester.pump();
      expect(find.byIcon(Icons.bookmark_rounded), findsNothing);
      expect(client.requests, hasLength(1));
    });

    testWidgets('a series removed goes when the server says so',
        (tester) async {
      client.list.add(item);
      await MyList.instance.refresh();
      await open(tester);
      await answer(tester, [_entry('X', followed: true)]);
      await tester.tap(find.text('Solo le mie'));
      await tester.pump();

      final done = MyList.instance.toggle(item);
      repo.write.complete();
      await done;
      await tester.pump();
      expect(client.requests, hasLength(2));
      await answer(tester, [_entry('X')]);
      expect(find.text('X'), findsNothing);
      expect(find.text(_mineEmpty), findsOneWidget);
    });
  });
}
