// Regression (La mia lista): un caricamento fallito (server spento, in sync,
// timeout) lasciava `MyList.failed == true` con `items` vuoto e `supported`
// ancora true, e le schermate decidevano solo su `items.isEmpty`/`supported`:
// il telefono diceva «Non hai ancora salvato nessun titolo.» (falso e
// definitivo) e il TV lo stesso, senza «Riprova». La lista si carica una sola
// volta per sessione (initState della shell/home), e il pull-to-refresh della
// home non ricarica MyList, quindi i titoli salvati restavano invisibili fino
// alla riapertura dell'app. Il desktop (desktop_my_list_pane.dart) già
// distingueva i due casi.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:pileus/features/media/presentation/my_list_screen.dart';
import 'package:pileus/mobile/mobile_my_list_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeClient implements MediaGrpcClient {
  List<MyListItem> stored = [];
  Object? failGet;
  int gets = 0;

  @override
  Future<MyListResponse> getMyList(MyListRequest request) async {
    gets++;
    if (failGet != null) throw failGet!;
    return MyListResponse(items: stored);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  final list = MyList.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    final auth = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<AuthInterceptor>(auth);
    getIt.registerSingleton<MediaRepository>(MediaRepository(prefs, auth));
    list.resetForTest();
  });

  tearDown(() async => getIt.reset());

  /// Il server è spento: il GetMyList fallisce (non UNIMPLEMENTED).
  Future<void> failedLoad() async {
    client.failGet = const GrpcError.unavailable();
    await list.refresh();
    expect(list.failed, isTrue);
    expect(list.supported, isTrue);
    expect(list.items, isEmpty);
  }

  Future<void> mountMobile(WidgetTester tester) async {
    tester.view.physicalSize = const Size(414, 894);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: MobileMyListScreen()));
    await tester.pump();
  }

  Future<void> mountTv(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: MyListScreen()));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('il telefono: un caricamento fallito non dice «nulla salvato»',
      (tester) async {
    await failedLoad();
    await mountMobile(tester);

    expect(find.text('La mia lista non caricata.'), findsOneWidget,
        reason: 'un load fallito era mostrato come lista vuota');
    expect(find.text('Non hai ancora salvato nessun titolo.'), findsNothing);
    expect(find.text('Riprova'), findsOneWidget,
        reason: 'nessuna riprova: la lista si ricarica una volta per sessione');
  });

  testWidgets('il telefono: «Riprova» ricarica la lista', (tester) async {
    await failedLoad();
    await mountMobile(tester);

    final before = client.gets;
    await tester.tap(find.text('Riprova'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(client.gets, greaterThan(before),
        reason: 'il pulsante non riscaricava la lista');
  });

  testWidgets('il TV: un caricamento fallito non dice «nulla salvato»',
      (tester) async {
    await failedLoad();
    await mountTv(tester);

    expect(find.text('La mia lista non caricata.'), findsOneWidget,
        reason: 'un load fallito era mostrato come lista vuota');
    expect(find.text('Non hai ancora salvato nessun titolo.'), findsNothing);
    expect(find.text('Riprova'), findsOneWidget);
  });

  testWidgets('il TV: «Riprova» ricarica la lista', (tester) async {
    await failedLoad();
    await mountTv(tester);

    final before = client.gets;
    await tester.tap(find.text('Riprova'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(client.gets, greaterThan(before));
  });

  testWidgets('la lista vuota davvero resta «nulla salvato», senza Riprova',
      (tester) async {
    await list.refresh(); // server su, lista vuota
    expect(list.failed, isFalse);
    await mountMobile(tester);
    expect(find.text('Non hai ancora salvato nessun titolo.'), findsOneWidget);
    expect(find.text('Riprova'), findsNothing);
    await mountTv(tester);
    expect(find.text('Non hai ancora salvato nessun titolo.'), findsOneWidget);
    expect(find.text('Riprova'), findsNothing);
  });
}
