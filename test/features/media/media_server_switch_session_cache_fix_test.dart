import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One fake server. Every answer is labelled with [name], so a hit on the
/// session caches can be told apart from a fresh RPC to the new server.
class _FakeServer implements MediaGrpcClient {
  _FakeServer(this.name);
  final String name;
  int detailsCalls = 0;
  int filtersCalls = 0;
  int streamsCalls = 0;

  @override
  Future<DetailsResponse> getDetails(DetailsRequest request,
      {bool urgent = false}) async {
    detailsCalls++;
    return DetailsResponse(
        item: CatalogItem(id: request.mediaId),
        movie: MovieDetails(plot: '$name plot'));
  }

  @override
  Future<SearchFiltersResponse> getSearchFilters(
      SearchFiltersRequest request) async {
    filtersCalls++;
    return SearchFiltersResponse(filters: [SearchFilter(id: '$name-genre')]);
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

  // What rebuildGrpcClients does to the client: the registration is replaced,
  // while a hero/player that captured getIt<MediaRepository>() earlier keeps
  // holding this same repository instance (its `_client` getter re-resolves).
  Future<void> swapClient(MediaGrpcClient c) async {
    if (getIt.isRegistered<MediaGrpcClient>()) {
      getIt.unregister<MediaGrpcClient>();
    }
    getIt.registerSingleton<MediaGrpcClient>(c);
  }

  Future<MediaRepository> setUpWith(MediaGrpcClient client) async {
    SharedPreferences.setMockInitialValues({});
    await swapClient(client);
    return MediaRepository(
        await SharedPreferences.getInstance(), AuthInterceptor());
  }

  tearDown(() async {
    await getIt.reset();
  });

  // Regression: `_checkSessionClient()` dropped the streams/browse caches on
  // a server switch but not the details cache, and getDetails never called
  // it — so a screen holding the old repository answered title/plot for the
  // whole 5-minute TTL with the server that was just left.
  test('details do not survive a server switch', () async {
    final a = _FakeServer('A');
    repo = await setUpWith(a);
    expect((await repo.getDetails('movies', 'm1')).movie.plot, 'A plot');
    expect(a.detailsCalls, 1);

    final b = _FakeServer('B');
    await swapClient(b);

    final second = await repo.getDetails('movies', 'm1');
    expect(b.detailsCalls, 1,
        reason: 'the new server must answer, not the old server\'s cache');
    expect(second.movie.plot, 'B plot');
  });

  // Same guard missing on getSearchFilters: its cache is keyed by pluginId
  // only and lasts 10 minutes.
  test('search filters do not survive a server switch', () async {
    final a = _FakeServer('A');
    repo = await setUpWith(a);
    expect(
        (await repo.getSearchFilters('movies')).filters.single.id, 'A-genre');
    expect(a.filtersCalls, 1);

    final b = _FakeServer('B');
    await swapClient(b);

    final second = await repo.getSearchFilters('movies');
    expect(b.filtersCalls, 1,
        reason: 'the new server must answer, not the old server\'s cache');
    expect(second.filters.single.id, 'B-genre');
  });

  // Contrast: the streams cache already had the guard, so a Play after a
  // switch reaches the new server even while the details card shows the old.
  test('contrast: streams already reach the new server', () async {
    final a = _FakeServer('A');
    repo = await setUpWith(a);
    await repo.getStreams('movies', 'm1');
    expect(a.streamsCalls, 1);

    final b = _FakeServer('B');
    await swapClient(b);
    await repo.getStreams('movies', 'm1');
    expect(b.streamsCalls, 1);
  });
}
