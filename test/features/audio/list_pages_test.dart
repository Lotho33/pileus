// A podcast of many years comes 150 episodes per answer (podcasts 0.3.5), a
// long playlist 500 songs: the app read the first page only, so the older
// ones were nowhere, and "Meno recenti" started from the middle of the show.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/list_pages.dart';
import 'package:pileus/features/audio/presentation/audio_actions.dart';
import 'package:pileus/features/audio/presentation/audio_collection_screen.dart';
import 'package:pileus/features/audio/presentation/tv/tv_audio_pages.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _perPage = 20;

class _Repo extends MediaRepository {
  _Repo(super.prefs, super.auth);
  int total = 50;
  bool down = false;
  final asked = <int>[];

  BrowseResponse _page(int page) => BrowseResponse(
        items: [
          for (var i = (page - 1) * _perPage;
              i < page * _perPage && i < total;
              i++)
            CatalogItem(id: 'e$i', title: 'Puntata $i', mediaType: 'podcast'),
        ],
        hasMore: page * _perPage < total,
      );

  @override
  Future<BrowseResponse> browse(String pluginId, String parentId, String c,
          {bool cache = false}) async =>
      _page(1);

  @override
  Future<BrowseResponse> browsePage(
      String pluginId, String parentId, int page) async {
    asked.add(page);
    if (down) throw const GrpcError.unavailable();
    return _page(page);
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(item: _show);

  @override
  Future<List<MyListItem>> getMyList() async => const [];
}

final _show = CatalogItem(
    id: 'show', title: 'Il podcast', mediaType: 'podcast', isDir: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    final auth = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(auth)
      ..registerSingleton<MediaRepository>(repo = _Repo(prefs, auth));
  });
  tearDown(getIt.reset);

  test('all the pages, in order, none twice', () async {
    final p = ListPages('pod', 'show');
    await p.first();
    expect(p.items, hasLength(20));
    expect(p.more, isTrue);
    await Future.wait([p.next(), p.next()]);
    expect(repo.asked, [2], reason: 'one request at a time');
    await p.all();
    expect(
        [for (final i in p.items) i.id], [for (var i = 0; i < 50; i++) 'e$i']);
    expect(p.more, isFalse);
  });

  test('a page that does not come is tried again, nothing is lost', () async {
    final p = ListPages('pod', 'show');
    await p.first();
    repo.down = true;
    await p.all();
    expect(p.failed, isTrue);
    expect(p.items, hasLength(20));
    repo.down = false;
    await p.all();
    expect(p.items, hasLength(50));
  });

  test('queueing or downloading a whole list takes all of it', () async {
    expect(await tracksIn('pod', _show, whole: false), hasLength(20));
    expect(repo.asked, isEmpty, reason: 'the latest is on the first page');
    expect(await tracksIn('pod', _show), hasLength(50));
  });

  Future<void> show(WidgetTester tester, Widget w, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(BlocProvider(
        create: (_) => ContinueWatchingBloc(repo),
        child: MaterialApp(home: w)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('phone: the older ones come while scrolling', (tester) async {
    await show(tester, AudioCollectionScreen(pluginId: 'pod', item: _show),
        const Size(414, 894));
    expect(find.text('20+ episodi'), findsOneWidget);
    expect(repo.asked, isEmpty, reason: 'nobody got there yet');
    for (var i = 0; i < 12 && find.text('Puntata 49').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Puntata 49'), findsOneWidget);
    expect(repo.asked, [2, 3]);
  });

  testWidgets('phone: oldest first starts from the very first', (tester) async {
    await show(tester, AudioCollectionScreen(pluginId: 'pod', item: _show),
        const Size(414, 1400));
    await tester.tap(find.text('Più recenti'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('50 episodi'), findsOneWidget);
    expect(find.text('Puntata 49'), findsOneWidget);
    expect(find.text('Puntata 0'), findsNothing);
  });

  testWidgets('TV: the older ones come going down', (tester) async {
    await show(tester, TvAudioList('pod', _show), const Size(960, 540));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 300));
    for (var i = 0; i < 49; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('Puntata 49'), findsOneWidget);
    expect(find.text('50 episodi'), findsOneWidget);
    expect(repo.asked, [2, 3]);
  });
}
