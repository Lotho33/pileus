// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/audio_collection_screen.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

CatalogItem _song(int i) => CatalogItem(
    id: 's$i',
    title: 'Canzone numero $i',
    mediaType: 'music',
    isDir: false,
    extra: const [MapEntry('kind', 'song')]);

/// Un server con le playlist, la cui cancellazione può essere rifiutata.
class _Repo extends MediaRepository {
  _Repo(super.prefs, super.auth);
  final lists = <String, Playlist>{};
  final deleted = <String>[];
  bool refuseDelete = false;
  var _n = 0;

  @override
  Future<List<Playlist>> getPlaylists() async => [
        for (final p in lists.values)
          p.clone()
            ..count = p.items.length
            ..items.clear()
      ];

  @override
  Future<Playlist> getPlaylist(String id) async {
    final p = lists[id] ?? (throw const GrpcError.notFound());
    return p.clone()..count = p.items.length;
  }

  @override
  Future<Playlist> savePlaylist(Playlist p, {bool setItems = false}) async {
    if (p.id.isEmpty) {
      final made = p.clone()..id = 'p${_n++}';
      return lists[made.id] = made;
    }
    return lists[p.id]!;
  }

  @override
  Future<void> deletePlaylist(String id) async {
    if (refuseDelete) throw const GrpcError.unavailable();
    deleted.add(id);
    lists.remove(id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final playlists = AudioPlaylists.instance;
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    repo = _Repo(prefs, getIt<AuthInterceptor>());
    getIt.registerSingleton<MediaRepository>(repo);
    playlists.resetForTest();
    MyList.instance.resetForTest();
  });

  tearDown(() {
    AudioController.instance.queue.clear();
    getIt.reset();
  });

  // Niente pumpAndSettle: la pagina ha animazioni che non si fermano mai.
  Future<void> pumpOn(WidgetTester tester, [int n = 12]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> mountOwn(WidgetTester tester, String id) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      debugShowCheckedModeBanner: false,
      home: AudioCollectionScreen.own('yt', id),
    ));
    await pumpOn(tester);
  }

  /// Menu «⋮» → «Elimina playlist» → conferma nella dialog.
  /// Il primo «⋮» è quello della pagina: un altro c'è su ogni canzone.
  Future<void> deleteFromMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Altro').first);
    await pumpOn(tester);
    expect(find.text('Elimina playlist'), findsOneWidget,
        reason: 'il menu della playlist non è aperto');
    await tester.tap(find.text('Elimina playlist'));
    await pumpOn(tester);
    expect(find.text('Elimina'), findsOneWidget,
        reason: 'la dialog di conferma non è aperta');
    await tester.tap(find.text('Elimina'));
    await pumpOn(tester, 16);
  }

  testWidgets('un «Elimina playlist» rifiutato dal server non resta muto',
      (tester) async {
    final p = await playlists
        .create('yt', 'Le mie', [AudioTrack.fromItem('yt', _song(1))]);
    expect(p, isNotNull);
    repo.refuseDelete = true;

    await mountOwn(tester, p!.id);
    expect(find.text('Le mie'), findsWidgets,
        reason: 'la playlist non è montata');

    await deleteFromMenu(tester);

    expect(repo.deleted, isEmpty,
        reason: 'il server ha rifiutato, nessuna cancellazione è passata');
    expect(playlists.find(p.id), isNotNull,
        reason: 'il rollback deve rimettere la playlist al suo posto');
    expect(find.text('Non è stato possibile eliminare la playlist'),
        findsOneWidget,
        reason: 'il rifiuto non è mai comunicato all\'utente: la pagina '
            'resta aperta come se la playlist fosse stata eliminata');
    expect(find.byTooltip('Altro').first, findsOneWidget,
        reason: 'la pagina non deve chiudersi su un\'azione non eseguita');
    expect(tester.takeException(), isNull);
  });

  testWidgets('un «Elimina playlist» accettato chiude la pagina',
      (tester) async {
    final p = await playlists
        .create('yt', 'Le mie', [AudioTrack.fromItem('yt', _song(1))]);
    expect(p, isNotNull);

    await mountOwn(tester, p!.id);
    await deleteFromMenu(tester);

    expect(repo.deleted, [p.id]);
    expect(playlists.find(p.id), isNull);
    expect(
        find.text('Non è stato possibile eliminare la playlist'), findsNothing);
    expect(find.text('Le mie'), findsNothing,
        reason: 'la pagina della playlist eliminata è rimasta aperta');
    expect(tester.takeException(), isNull);
  });
}
