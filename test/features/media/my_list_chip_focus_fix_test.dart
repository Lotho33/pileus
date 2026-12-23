// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:pileus/features/media/presentation/my_list_screen.dart';
import 'package:pileus/shared/widgets/media_catalog_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "La mia lista" with a saved title from two plugins, so the chip row
/// (Tutti, p1, p2) shows on the TV screen.
class _FakeClient implements MediaGrpcClient {
  List<MyListItem> stored = [];

  @override
  Future<MyListResponse> getMyList(MyListRequest request) async =>
      MyListResponse(items: stored);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MyListItem _item(String plugin, String id) => MyListItem(
    pluginId: plugin, mediaId: id, title: id.toUpperCase(), mediaType: 'movie');

FocusNode? _focusNodeOf(WidgetTester tester, String label) =>
    Focus.of(tester.element(find.text(label)));

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late AuthInterceptor auth;
  final list = MyList.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient()..stored = [_item('p1', 'a'), _item('p2', 'b')];
    auth = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<AuthInterceptor>(auth);
    getIt.registerSingleton<MediaRepository>(MediaRepository(prefs, auth));
    list.resetForTest();
  });

  tearDown(() async => getIt.reset());

  testWidgets('a plugin chip activated with the remote keeps the focus',
      (tester) async {
    await tester.runAsync(list.refresh);
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: MyListScreen()));
    await tester.pump();
    await tester.pump();
    expect(find.text('p1'), findsOneWidget);
    expect(find.text('p2'), findsOneWidget);

    // From the first card up to the chips, then along the row to the last.
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(FocusManager.instance.primaryFocus, _focusNodeOf(tester, 'Tutti'));
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(FocusManager.instance.primaryFocus, _focusNodeOf(tester, 'p1'));
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(FocusManager.instance.primaryFocus, _focusNodeOf(tester, 'p2'));

    // OK on p2: the chip row is rebuilt around the shared node, which now
    // sits on p2 — the focus must stay on the chip just activated, not fall
    // back to the one focused before it (p1).
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.byType(MediaCatalogCard), findsOneWidget); // p2's only title
    expect(
      FocusManager.instance.primaryFocus,
      _focusNodeOf(tester, 'p2'),
      reason: 'the chip just activated keeps the focus',
    );

    // And back along the row to "Tutti": the same on the way back.
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(FocusManager.instance.primaryFocus, _focusNodeOf(tester, 'p1'));
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(FocusManager.instance.primaryFocus, _focusNodeOf(tester, 'Tutti'));
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.byType(MediaCatalogCard), findsNWidgets(2)); // back to both
    expect(
      FocusManager.instance.primaryFocus,
      _focusNodeOf(tester, 'Tutti'),
      reason: 'the chip just activated keeps the focus',
    );
  });
}
