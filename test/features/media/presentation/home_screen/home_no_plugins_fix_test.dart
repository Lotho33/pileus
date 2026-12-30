// Regression (Android TV, prima installazione): con un server senza plugin la
// home era solo la scritta «Nessun plugin disponibile», senza niente a fuoco:
// col telecomando non si arrivava né alle Impostazioni né al cambio profilo.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogResponse,
        PluginInfo,
        SearchFilter,
        SearchFiltersResponse;
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_event.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/home_screen.dart';

class _FakeRepo implements MediaRepository {
  List<PluginInfo> plugins = [];
  bool down = false;
  @override
  bool serverHasPlugins = false;

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<PluginInfo>> listPlugins() async =>
      down ? throw const GrpcError.unavailable('giù') : plugins;

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
          String pluginId, String catalogId,
          {int page = 1,
          int ttlSeconds = 0,
          bool forceRefresh = false}) async =>
      (
        catalog: CatalogResponse(items: const [], hasMore: false),
        fromCache: false,
        stale: false,
      );

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      null;

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => null;

  @override
  Future<Never> getMyList() =>
      throw const GrpcError.unimplemented('no my list');

  @override
  Future<SearchFiltersResponse> getSearchFilters(String pluginId) async =>
      SearchFiltersResponse(filters: [SearchFilter(id: 'genre')]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuth implements AuthBloc {
  final events = <AuthEvent>[];

  @override
  void add(AuthEvent event) => events.add(event);
  @override
  AuthState get state => const AuthInitial();
  @override
  Stream<AuthState> get stream => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _plugin = PluginInfo(
  pluginId: 'p0',
  name: 'Plugin p0',
  catalogs: [CatalogDef(id: 'c0')],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRepo repo;
  late _FakeAuth auth;

  setUp(() {
    repo = _FakeRepo();
    auth = _FakeAuth();
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerSingleton<AuthBloc>(auth);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  // No pumpAndSettle: the home has looping animations.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<GoRouter> mountHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
      GoRoute(
        path: '/settings',
        builder: (_, __) => Scaffold(
          body: TextButton(
            autofocus: true,
            onPressed: () {},
            child: const Text('pagina impostazioni'),
          ),
        ),
      ),
    ]);
    final bloc = getIt<PluginBloc>();
    addTearDown(bloc.close);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await settle(tester);
    return router;
  }

  bool focusIn(WidgetTester tester, String label) {
    final c = FocusManager.instance.primaryFocus?.context;
    if (c == null) return false;
    var found = false;
    void visit(Element e) {
      if (e.widget is Text && (e.widget as Text).data == label) found = true;
      if (!found) e.visitChildren(visit);
    }

    visit(c as Element);
    return found;
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await settle(tester);
  }

  testWidgets('senza plugin: fuoco su Riprova, Impostazioni e profilo a destra',
      (tester) async {
    await mountHome(tester);
    expect(find.textContaining('dashboard di Mycelium'), findsOneWidget);
    expect(focusIn(tester, 'Riprova'), isTrue);

    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusIn(tester, 'Impostazioni'), isTrue);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusIn(tester, 'Cambia profilo'), isTrue);
    await key(tester, LogicalKeyboardKey.enter);
    expect(auth.events.single, isA<SwitchProfileEvent>());

    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text('pagina impostazioni'), findsOneWidget);
  });

  testWidgets('il primo plugin installato fa comparire la home da solo',
      (tester) async {
    await mountHome(tester);
    repo.plugins = [_plugin];
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(find.text('Nessun plugin installato'), findsNothing);
    expect(find.text('Plugin p0'), findsWidgets);
  });

  testWidgets(
      'un plugin che arriva con le Impostazioni aperte non ruba il fuoco',
      (tester) async {
    final router = await mountHome(tester);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.enter);
    expect(focusIn(tester, 'pagina impostazioni'), isTrue);

    repo.plugins = [_plugin];
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(focusIn(tester, 'pagina impostazioni'), isTrue);

    router.pop();
    await settle(tester);
    expect(find.text('Nessun plugin installato'), findsNothing);
    expect(find.text('Plugin p0'), findsWidgets);
  });

  testWidgets('tutti nascosti: lo dice, e il fuoco parte da Impostazioni',
      (tester) async {
    repo.serverHasPlugins = true;
    await mountHome(tester);
    expect(find.text('Tutti i plugin sono nascosti'), findsOneWidget);
    expect(find.text('Riprova'), findsNothing);
    expect(focusIn(tester, 'Impostazioni'), isTrue);
  });

  testWidgets('server giù al primo avvio: stesse uscite, e la home torna da sé',
      (tester) async {
    repo.down = true;
    await mountHome(tester);
    expect(find.text('Impossibile raggiungere il server'), findsOneWidget);
    expect(focusIn(tester, 'Riprova'), isTrue);
    expect(find.text('Impostazioni'), findsOneWidget);
    expect(find.text('Cambia profilo'), findsOneWidget);

    repo
      ..down = false
      ..plugins = [_plugin];
    await tester.pump(const Duration(seconds: 11));
    await settle(tester);
    expect(find.text('Impossibile raggiungere il server'), findsNothing);
  });
}
