// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_my_list_pane.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/data/plugin_prefs.dart';
import 'package:pileus/features/media/my_list.dart';

/// The desktop's only GetMyList of a session fails once — a blip while the
/// bootstrap runs (Wi-Fi down, mycelium reloading) — and answers with a real
/// saved title from then on.
class _FlakyMyListRepo extends MediaRepository {
  _FlakyMyListRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  int myListCalls = 0;

  @override
  Future<List<MyListItem>> getMyList() async {
    myListCalls++;
    if (myListCalls == 1) {
      throw const GrpcError.unavailable('server unreachable');
    }
    return [MyListItem(
        pluginId: 'p1', mediaId: 'a', title: 'IL FILM', mediaType: 'movie')];
  }

  @override
  Future<List<PluginInfo>> listPlugins() async => const [];

  @override
  Future<PluginPrefs> loadPluginPrefs() async => const PluginPrefs();
}

Future<_FlakyMyListRepo> _pumpPane(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final repo = _FlakyMyListRepo(prefs);
  await getIt.reset();
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerSingleton<AuthInterceptor>(
      AuthInterceptor()..setCredentials('jwt', 'anna'));
  getIt.registerSingleton<MediaRepository>(repo);
  addTearDown(getIt.reset);
  MyList.instance.resetForTest();
  addTearDown(MyList.instance.resetForTest);

  await tester.pumpWidget(const MaterialApp(home: DesktopMyListPane()));
  return repo;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'un primo GetMyList fallito lascia «La mia lista» con «Riprova» '
      'invece che di «Non hai ancora salvato nessun titolo.»', (tester) async {
    final repo = await _pumpPane(tester);

    // The one refresh DesktopShell.initState issues for the whole session.
    MyList.instance.refresh();
    await tester.pump();
    await tester.pump();

    expect(find.text('Non hai ancora salvato nessun titolo.'), findsNothing,
        reason: 'the load failed: an empty list is not "nothing saved"');
    expect(find.text('Riprova'), findsOneWidget);

    // No automatic retry: the desktop still loads the list once.
    await tester.pump(const Duration(seconds: 30));
    expect(repo.myListCalls, 1);
    expect(MyList.instance.items, isEmpty);

    // "Riprova" re-issues the load and the saved title shows up.
    await tester.tap(find.text('Riprova'));
    await tester.pump();
    await tester.pump();
    expect(repo.myListCalls, 2);
    expect(MyList.instance.items, hasLength(1));
    expect(find.text('Non hai ancora salvato nessun titolo.'), findsNothing);
    expect(find.textContaining('IL FILM'), findsWidgets);

    await tester.pump(const Duration(seconds: 5));
  });
}
