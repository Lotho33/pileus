import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One fake server. The `*Gate` completers park an answer, so a call can still
/// be in flight when the client registration is swapped underneath it. A null
/// [streamId] makes GetStreams answer with an empty list (never cached).
class _FakeServer implements MediaGrpcClient {
  _FakeServer(this.name, {this.streamId});
  final String name;
  final String? streamId;
  int detailsCalls = 0;
  int filtersCalls = 0;
  int streamsCalls = 0;
  int browseCalls = 0;
  Completer<StreamsResponse>? streamsGate;
  Completer<SearchFiltersResponse>? filtersGate;
  Completer<DetailsResponse>? detailsGate;
  Completer<BrowseResponse>? browseGate;

  @override
  Future<DetailsResponse> getDetails(DetailsRequest request,
      {bool urgent = false}) {
    detailsCalls++;
    final gate = detailsGate;
    if (gate != null) return gate.future;
    return Future.value(
        DetailsResponse(item: CatalogItem(id: request.mediaId)));
  }

  @override
  Future<SearchFiltersResponse> getSearchFilters(SearchFiltersRequest request) {
    filtersCalls++;
    final gate = filtersGate;
    if (gate != null) return gate.future;
    return Future.value(
        SearchFiltersResponse(filters: [SearchFilter(id: '$name-genre')]));
  }

  @override
  Future<StreamsResponse> getStreams(StreamsRequest request) {
    streamsCalls++;
    final gate = streamsGate;
    if (gate != null) return gate.future;
    return Future.value(StreamsResponse(
        sources: [if (streamId != null) StreamSource(id: '$name-source')]));
  }

  @override
  Future<BrowseResponse> browse(BrowseRequest request) {
    browseCalls++;
    final gate = browseGate;
    if (gate != null) return gate.future;
    return Future.value(BrowseResponse(items: [CatalogItem(id: name)]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MediaRepository repo;

  // What rebuildGrpcClients does to the client: the registration is replaced,
  // while a screen/bloc that captured getIt<MediaRepository>() earlier keeps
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

  // Regression: `_checkSessionClient()` cleared the value caches on a server
  // switch but not the four `*_InFlight` maps. A call still on the wire over
  // the old channel stayed reachable under the same key, so a retry — the user
  // watching the spinner and tapping Play again — rejoined the old future
  // instead of asking the new server: no RPC ever reached it, and when the old
  // channel finally answered, the screen got the old server's content.
  test('an in-flight getStreams does not survive a server switch', () async {
    final a = _FakeServer('A')..streamsGate = Completer<StreamsResponse>();
    repo = await setUpWith(a);

    final first = repo.getStreams('movies', 'm1');
    await pumpEventQueue();
    expect(a.streamsCalls, 1);

    final b = _FakeServer('B', streamId: 'B');
    await swapClient(b);

    final second = repo.getStreams('movies', 'm1');
    expect(b.streamsCalls, 1,
        reason: 'the retry must fire a new RPC on the new server, not rejoin '
            'the old server\'s in-flight future');

    a.streamsGate!.complete(
        StreamsResponse(sources: [StreamSource(id: 'from-the-old-server')]));
    expect((await second).sources.single.id, 'B-source');
    await first;
  });

  // GetSearchFilters: its value cache *is* cleared by _checkSessionClient, its
  // in-flight map is not.
  test('an in-flight GetSearchFilters does not survive a server switch',
      () async {
    final a = _FakeServer('A')
      ..filtersGate = Completer<SearchFiltersResponse>();
    repo = await setUpWith(a);

    final first = repo.getSearchFilters('movies');
    await pumpEventQueue();
    expect(a.filtersCalls, 1);

    final b = _FakeServer('B');
    await swapClient(b);

    final second = repo.getSearchFilters('movies');
    expect(b.filtersCalls, 1,
        reason: 'the retry must reach the new server even though the filters '
            'value cache was already dropped');

    a.filtersGate!
        .complete(SearchFiltersResponse(filters: [SearchFilter(id: 'old')]));
    expect((await second).filters.single.id, 'B-genre');
    await first;
  });

  // Same mechanism for the other two maps, through their cached entry points.
  test('an in-flight GetDetails/GetBrowse do not survive a server switch',
      () async {
    final a = _FakeServer('A')
      ..detailsGate = Completer<DetailsResponse>()
      ..browseGate = Completer<BrowseResponse>();
    repo = await setUpWith(a);

    final details = repo.getDetails('movies', 'm1');
    final browse = repo.browse('movies', 'p1', 'c1', cache: true);
    await pumpEventQueue();
    expect(a.detailsCalls, 1);
    expect(a.browseCalls, 1);

    final b = _FakeServer('B');
    await swapClient(b);

    await repo.getDetails('movies', 'm1');
    expect(b.detailsCalls, 1);
    await repo.browse('movies', 'p1', 'c1', cache: true);
    expect(b.browseCalls, 1);

    a.detailsGate!.complete(DetailsResponse(item: CatalogItem(id: 'old')));
    a.browseGate!.complete(BrowseResponse(items: [CatalogItem(id: 'old')]));
    await details;
    await browse;
  });

  // The other half: a call already on the wire when the switch happened keeps
  // running, and its answer belongs to the server that was left. Caching it
  // would hand the *next* reader the old server's streams for the whole TTL —
  // the very leak `_checkSessionClient` exists to prevent — and its `finally`
  // would also evict the in-flight entry a fresh call has taken over.
  test('the old server\'s late answer does not land in the caches', () async {
    final a = _FakeServer('A')..streamsGate = Completer<StreamsResponse>();
    repo = await setUpWith(a);

    final first = repo.getStreams('movies', 'm1');
    await pumpEventQueue();

    final b = _FakeServer('B');
    await swapClient(b);
    await repo.getStreams('movies', 'm1'); // empty sources: never cached

    a.streamsGate!
        .complete(StreamsResponse(sources: [StreamSource(id: 'old-source')]));
    await first;

    await repo.getStreams('movies', 'm1');
    expect(b.streamsCalls, 2,
        reason: 'the late answer from the old server must not be cached as if '
            'it came from the new one');
  });
}
