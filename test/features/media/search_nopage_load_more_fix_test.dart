import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogItem, MediaGrpcClient, SearchRequest, SearchResponse;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_event.dart';
import 'package:pileus/features/media/bloc/discovery_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/paging.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Regression: a plugin whose `get_search` answers with a plain array (the
/// minimal shape plugins are allowed to return) never paginates — the server
/// falls back to `has_more = len(items) > 0`, so every page says "there is
/// more" and returns the same items forever. The search results rebuild the
/// trailing "Carica altri" card while `canAutoLoadMore` holds and re-dispatch
/// LoadMoreSearchEvent (search_screen/results.dart _loadMore): _onLoadMoreSearch
/// deduplicated the page into `newItems` but only used it to append, keeping
/// `hasMore` from the plugin and advancing `searchPage` anyway. On a TV the row
/// never reached its end, the loading card stayed for good and every focus back
/// inside `loadAhead` asked the plugin for another page.
class _FakeClient implements MediaGrpcClient {
  final List<int> pages = [];

  /// The same items on every page (a plugin that doesn't paginate) or one
  /// fresh page per request (an honest one).
  final bool paginates;

  _FakeClient({this.paginates = false});

  @override
  Future<SearchResponse> search(SearchRequest request) async {
    pages.add(request.page);
    return SearchResponse(
      items: [
        for (var i = 0; i < 2; i++)
          CatalogItem(
            id: paginates ? 'p${request.page}-$i' : 'fixed-$i',
            title: 'Item',
            posterUrl: 'http://x/$i.jpg',
          ),
      ],
      hasMore: true,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late MediaRepository repo;

  Future<void> start({bool paginates = false}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient(paginates: paginates);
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

  /// Repeats what the trailing card of the search results does on every
  /// rebuild (search_screen/results.dart `_loadMore`): while
  /// `canAutoLoadMore` holds, a LoadMoreSearchEvent is dispatched.
  Future<void> scrollToEnd(DiscoveryBloc bloc) async {
    for (var round = 0; round < 8; round++) {
      final s = bloc.state;
      if (s is! DiscoveryLoaded || !canAutoLoadMore(s)) return;
      bloc.add(const LoadMoreSearchEvent());
      await settle();
    }
  }

  test(
      'plain-array plugin: a search load-more that adds nothing new stops the '
      'row instead of paging forever', () async {
    await start();
    final bloc = DiscoveryBloc(repo);
    bloc.add(const SearchRequestEvent(pluginId: 'a', query: 'mat'));
    await settle();
    final first = bloc.state as DiscoveryLoaded;
    expect(first.items.length, 2);
    expect(first.hasMore, isTrue);

    await scrollToEnd(bloc);

    final last = bloc.state as DiscoveryLoaded;
    // Without the fix: one Search per rebuild round (8 requests), the same 2
    // cards on screen, searchPage climbing to 9 and hasMore still true — the
    // "Carica altri" card never goes away.
    expect([for (final i in last.items) i.id], ['fixed-0', 'fixed-1']);
    expect(client.pages, [1, 2]);
    expect(last.searchPage, 1);
    expect(last.hasMore, isFalse);
    expect(last.isLoadingMore, isFalse);
    expect(canAutoLoadMore(last), isFalse);
    await bloc.close();
  });

  test('control: a plugin that paginates honestly still keeps growing',
      () async {
    await start(paginates: true);
    final bloc = DiscoveryBloc(repo);
    bloc.add(const SearchRequestEvent(pluginId: 'a', query: 'mat'));
    await settle();

    await scrollToEnd(bloc);

    final last = bloc.state as DiscoveryLoaded;
    expect(client.pages, [1, 2, 3, 4, 5, 6, 7, 8, 9]);
    expect(last.items.length, 18);
    expect(last.searchPage, 9);
    expect(last.hasMore, isTrue);
    await bloc.close();
  });
}
