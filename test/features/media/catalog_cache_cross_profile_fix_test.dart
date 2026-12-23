import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Catalog content that follows the active profile's own plugin settings
/// (region/language/filters/sort are saved per profile — see
/// savePluginSetting(pluginId, profileId, …)), so two profiles asking for the
/// same `$pluginId/$catalogId` legitimately get different answers.
class _FakeClient implements MediaGrpcClient {
  String title = 'Film di A';
  int calls = 0;

  @override
  Future<CatalogResponse> getCatalog(CatalogRequest request) async {
    calls++;
    return CatalogResponse(items: [
      CatalogItem(
        id: 'x',
        title: title,
        posterUrl: 'p',
        logoMeta: LogoMeta(width: 600, height: 200, halo: 'light'),
      ),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The persisted catalog cache (`layoutcache:<plugin>/<catalog>/<page>`) was
/// keyed without the profile, so on a device where profiles share one
/// SharedPreferences (web/PWA = localStorage) the home served the *other*
/// profile's rows: AuthBloc's switch-profile path resets the blocs but nothing
/// ever cleared or scoped these rows, and DiscoveryBloc only re-fetches a row
/// `stale` (past the 24 h TTL) — a switch minutes later showed the wrong
/// catalog for up to a day.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late _FakeClient client;

  Future<void> start(Map<String, Object> stored) async {
    SharedPreferences.setMockInitialValues(stored);
    prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    getIt.registerSingleton<MediaGrpcClient>(client);
  }

  tearDown(() async => getIt.reset());

  test('switching profile does not serve the previous profile\'s cached row',
      () async {
    await start({});
    final interceptor = AuthInterceptor()..setCredentials('jwt-a', 'anna');
    // One repository, as injection.dart registers it: the interceptor is the
    // same object AuthBloc.setCredentials updates in place on a switch.
    final repo = MediaRepository(prefs, interceptor);

    final a = await repo.getCatalog('plug', 'top');
    expect(a.fromCache, isFalse);
    expect(a.catalog.items.single.title, 'Film di A');

    // Profile B, minutes later: no forceRefresh on the way in (only the
    // manual pull-to-refresh passes it).
    interceptor.setCredentials('jwt-b', 'bella');
    client.title = 'Film di B';
    final calls = client.calls;

    final b = await repo.getCatalog('plug', 'top');
    expect(client.calls, calls + 1, reason: 'B must not be served from disk');
    expect(b.fromCache, isFalse);
    expect(b.catalog.items.single.title, 'Film di B');
  });

  test('each profile keeps its own row, so switching back is still from disk',
      () async {
    await start({});
    final aRepo = MediaRepository(
        prefs, AuthInterceptor()..setCredentials('jwt-a', 'anna'));
    final bInterceptor = AuthInterceptor()..setCredentials('jwt-b', 'bella');
    final bRepo = MediaRepository(prefs, bInterceptor);

    client.title = 'Film di A';
    await aRepo.getCatalog('plug', 'top');
    client.title = 'Film di B';
    await bRepo.getCatalog('plug', 'top');
    expect(prefs.getKeys(), contains('layoutcache:anna/plug/top/1'));
    expect(prefs.getKeys(), contains('layoutcache:bella/plug/top/1'));

    // Back to A: its own row, with no second network call.
    client.title = 'Film di A again';
    final calls = client.calls;
    final back = await aRepo.getCatalog('plug', 'top');
    expect(back.fromCache, isTrue);
    expect(client.calls, calls);
    expect(back.catalog.items.single.title, 'Film di A');
  });
}
