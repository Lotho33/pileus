import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Filters are labelled with the profile the interceptor is currently holding,
/// so a cached answer can be told apart from a fresh RPC for the new profile.
class _FakeClient implements MediaGrpcClient {
  _FakeClient(this.interceptor);
  final AuthInterceptor interceptor;
  int filtersCalls = 0;
  int streamsCalls = 0;

  @override
  Future<SearchFiltersResponse> getSearchFilters(
      SearchFiltersRequest request) async {
    filtersCalls++;
    final profile = interceptor.profileId ?? '';
    return SearchFiltersResponse(
        filters: [SearchFilter(id: '$profile-${request.pluginId}-filters')]);
  }

  @override
  Future<StreamsResponse> getStreams(StreamsRequest request) async {
    streamsCalls++;
    return StreamsResponse();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MediaRepository repo;
  late AuthInterceptor interceptor;
  late _FakeClient client;

  Future<void> setUpWith() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    interceptor = AuthInterceptor();
    interceptor.setCredentials('jwt', 'profile-A');
    client = _FakeClient(interceptor);
    getIt.registerSingleton<MediaGrpcClient>(client);
    repo = MediaRepository(prefs, interceptor);
  }

  tearDown(() async {
    await getIt.reset();
  });

  // Regression: getSearchFilters was keyed by pluginId alone, while a profile
  // switch only swaps the interceptor credentials (AuthBloc._onSelectProfile)
  // and never rebuilds the client, so _checkSessionClient cleared nothing.
  // Profile B was served profile A's filters for the whole 10-minute TTL —
  // unlike browse/details/getStreams, which are profile-scoped.
  test('profile switch: the filters cache is profile-scoped, like streams',
      () async {
    await setUpWith();
    const limit = Duration(seconds: 2);

    await repo.getSearchFilters('plug').timeout(limit);
    expect(client.filtersCalls, 1);

    // What AuthBloc._onSelectProfile does on a profile change.
    interceptor.setCredentials('jwt', 'profile-B');

    final filters = await repo.getSearchFilters('plug').timeout(limit);
    expect(filters.filters.single.id, 'profile-B-plug-filters',
        reason: 'profile B must not get profile A\'s cached filters');
    expect(client.filtersCalls, 2, reason: 'the new profile needs its own RPC');

    // Contrast: getStreams was already profile-scoped.
    await repo.getStreams('plug', 'media').timeout(limit);
    expect(client.streamsCalls, 1);
    interceptor.setCredentials('jwt', 'profile-C');
    await repo.getStreams('plug', 'media').timeout(limit);
    expect(client.streamsCalls, 2);
  });

  // The in-flight map must be keyed the same way, or a call started under
  // profile A is handed to profile B.
  test(
      'profile switch: an in-flight filters call is not shared across profiles',
      () async {
    await setUpWith();
    const limit = Duration(seconds: 2);

    final a = repo.getSearchFilters('plug').timeout(limit);
    interceptor.setCredentials('jwt', 'profile-B');
    final b = repo.getSearchFilters('plug').timeout(limit);
    expect(await a, isNot(await b),
        reason: 'B must not join A\'s in-flight filters call');
    expect((await b).filters.single.id, 'profile-B-plug-filters');
    expect(client.filtersCalls, 2);
  });
}
