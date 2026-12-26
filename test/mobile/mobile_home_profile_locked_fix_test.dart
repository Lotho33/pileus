// Regression (telefono, Home): un PROFILE_LOCKED arrivato in corso d'uso non
// reachgeva mai AuthBloc. `mobile_home_screen.dart` costruisce il suo
// DiscoveryBloc a mano passando solo `onSessionExpired`, e
// `DiscoveryBloc._onLoadCatalog`, su `isProfileLocked(e)`, chiama il callback
// (assente → no-op) e poi `return` senza emettere: la riga restava su
// `DiscoveryLoading` (spinner infinito) e nessun listener navigava su
// `/profiles` col dialog PIN. L'unica via d'uscita era chiudere l'app.
// Solo la factory DI (`injection.dart`) cabla `onProfileLocked`; qui si monta
// la vera schermata del telefono, come fa `mobile_home_catalog_error_fix_test`.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError, StatusCode;
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CatalogDef,
        CatalogResponse,
        PluginInfo,
        SearchFilter,
        SearchFiltersResponse;
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/active_plugin_controller.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/mobile/mobile_home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ogni `getCatalog` risponde come il server su un profilo protetto da PIN
/// whose lease è stato revocato (identico a `errProfileLocked`, vedi
/// `grpc_errors.dart`'s `isProfileLocked`).
class _LockedRepo implements MediaRepository {
  final List<String> requested = [];

  @override
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
      String pluginId, String catalogId,
      {int page = 1, int ttlSeconds = 0, bool forceRefresh = false}) async {
    requested.add(catalogId);
    throw const GrpcError.custom(StatusCode.permissionDenied,
        'profilo protetto da PIN: inserisci il PIN per usarlo');
  }

  @override
  Future<List<PluginInfo>> listPlugins() async => [_plugin()];

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];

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

/// Serve solo a `AuthBloc._onProfileLocked`, che rimbalza al selettore con
/// l'elenco dei profili locali (stessa approccio di
/// `auth_bloc_test.dart`'s `_ScriptedAuthRepository`: sottoclasse, niente mock
/// package).
class _ProfilesAuthRepository extends AuthRepository {
  _ProfilesAuthRepository(super.prefs, super.client, super.interceptor);

  @override
  Future<List<LocalProfile>> getLocalProfiles() async => [
        LocalProfile()
          ..profileId = 'p1'
          ..profileName = 'Farm'
          ..pinProtected = true,
      ];
}

PluginInfo _plugin() => PluginInfo(
      pluginId: 'p0',
      name: 'Plugin 0',
      isReady: true,
      catalogs: [
        CatalogDef(
            id: 'locked',
            name: 'Catalogo bloccato',
            disableHeroBackground: true),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _LockedRepo repo;

  setUp(() async {
    repo = _LockedRepo();
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(repo));
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(repo));
    getIt.registerLazySingleton<ActivePluginController>(
        ActivePluginController.new);
    // Same registration the real DI uses: the screens under test build their
    // own blocs, so this one is only here for the other consumers.
    getIt.registerFactory<DiscoveryBloc>(() => DiscoveryBloc(repo));
  });

  tearDown(() async => getIt.reset());

  // Il poll di PluginBloc (30 s) resta pendito: chiuderlo dentro il corpo del
  // test, non in tearDown — l'invariante sui timer gira prima dei tearDown.
  void stopPoll() => getIt<PluginBloc>().close();

  testWidgets(
      'PROFILE_LOCKED su una riga della Home rimbalza al selettore profili '
      'col PIN (AuthBloc avvisato)', (tester) async {
    // AuthBloc va costruito dentro il corpo del test, non in setUp: uno Stato
    // subscribed fuori dalla zona fake-async di testWidgets non processa mai
    // i suoi eventi (resta su AuthInitial qualsiasi cosa le arrivi).
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor()..setCredentials('jwt', 'p1');
    // Both are read straight off getIt by the production wiring
    // (injection.dart's dispatchProfileLocked + AuthBloc._onProfileLocked).
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    getIt.registerSingleton<AuthBloc>(
        AuthBloc(_ProfilesAuthRepository(
            prefs,
            AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
            interceptor)),
        dispose: (b) => b.close());

    tester.view.physicalSize = const Size(414, 894);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const MobileHomeScreen()),
    ]);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    // PluginsLoaded → la pagina plugin monta la riga → il LoadCatalogEvent
    // risponde PROFILE_LOCKED. Niente pumpAndSettle: la home ha animazioni che
    // non si fermano mai.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(repo.requested, contains('locked'),
        reason: 'la richiesta della riga non è mai partita');
    expect(getIt<AuthBloc>().state, isA<ProfileSelectionRequired>(),
        reason: 'il profilo bloccato non è mai segnalato ad AuthBloc: '
            'nessun rimbalzo al selettore, la home gira a vuoto');
    expect(
        (getIt<AuthBloc>().state as ProfileSelectionRequired)
            .openPinForProfileId,
        'p1');
    stopPoll();
  });
}
