import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogItem, MediaGrpcClient, SearchRequest, SearchResponse;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_event.dart';
import 'package:pileus/features/media/bloc/discovery_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Regression: the search screen opens with an empty query on purpose —
/// every plugin answers it with its default (popularity) ordering
/// (search_screen/view.dart) — and its results show the "Carica altri"
/// card whenever hasMore. But _onLoadMoreSearch dropped LoadMoreSearchEvent
/// whenever searchQuery and activeFilters were both empty, so page 2 of the
/// default search was unreachable with no feedback at all.
class _FakeClient implements MediaGrpcClient {
  final List<SearchRequest> requests = [];
  SearchResponse Function(SearchRequest request) responder =
      (r) => SearchResponse(
            items: [CatalogItem(id: 'page${r.page}', title: 'Page ${r.page}')],
            hasMore: true,
          );

  @override
  Future<SearchResponse> search(SearchRequest request) async {
    requests.add(request);
    return responder(request);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late MediaRepository repo;

  Future<void> start() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    final interceptor = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, interceptor, (_, __) async {}));
    repo = MediaRepository(prefs, interceptor);
  }

  tearDown(() async => getIt.reset());

  // Fire-and-forget async work inside the bloc/repository.
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 10));

  test(
      'empty-query search: LoadMoreSearchEvent fetches page 2 instead of '
      'being dropped in silence', () async {
    await start();
    final bloc = DiscoveryBloc(repo);
    bloc.add(const SearchRequestEvent(pluginId: 'a', query: ''));
    await settle();
    final first = bloc.state as DiscoveryLoaded;
    expect(first.searchQuery, '');
    expect(first.hasMore, isTrue);

    bloc.add(const LoadMoreSearchEvent());
    await settle();

    // Without the fix the guard returns early: no second request, items and
    // searchPage unchanged, and no loading/error state to show the user.
    expect(client.requests.map((r) => r.page).toList(), [1, 2]);
    final second = bloc.state as DiscoveryLoaded;
    expect([for (final i in second.items) i.id], ['page1', 'page2']);
    expect(second.searchPage, 2);
    expect(second.loadMoreFailed, isFalse);
    await bloc.close();
  });

  test('control: a non-empty query pages the same way', () async {
    await start();
    final bloc = DiscoveryBloc(repo);
    bloc.add(const SearchRequestEvent(pluginId: 'a', query: 'matrix'));
    await settle();

    bloc.add(const LoadMoreSearchEvent());
    await settle();

    expect(client.requests.map((r) => r.page).toList(), [1, 2]);
    await bloc.close();
  });
}
