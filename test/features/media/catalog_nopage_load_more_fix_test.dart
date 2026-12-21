import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogItem, CatalogRequest, CatalogResponse, MediaGrpcClient;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_event.dart';
import 'package:pileus/features/media/bloc/discovery_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/paging.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Regression: a plugin whose `get_catalog` answers with a plain array (the
/// minimal shape plugins are allowed to return) never paginates — the server
/// falls back to `has_more = len(items) > 0`, so every page says "there is
/// more" and returns the same 20 items forever. The home rows rebuild the
/// trailing card while `canAutoLoadMore` holds, and _onLoadMore advanced
/// `currentPage` and kept `hasMore` even when the page added nothing new: the
/// row never ended and the client hammered the plugin (one plugin Lua state
/// per call, so its next details/search read can answer "plugin busy").
class _FakeClient implements MediaGrpcClient {
  final List<int> pages = [];

  /// Same items on every page (a plugin that doesn't paginate) or one fresh
  /// page per request (an honest one): [_pageSize] items each.
  final bool paginates;

  _FakeClient({this.paginates = false});

  static const _pageSize = 20;

  @override
  Future<CatalogResponse> getCatalog(CatalogRequest request) async {
    pages.add(request.page);
    return CatalogResponse(
      items: [
        for (var i = 0; i < _pageSize; i++)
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

  /// Repeats what the trailing card of the home rows does on every rebuild
  /// (mobile_home_screen.dart, desktop_home_screen.dart, sections.dart):
  /// while `canAutoLoadMore` holds, a LoadMoreCatalogEvent is dispatched.
  Future<void> scrollToEnd(DiscoveryBloc bloc) async {
    for (var round = 0; round < 40; round++) {
      final s = bloc.state;
      if (s is! DiscoveryLoaded || !canAutoLoadMore(s, cap: kHomeRowMaxItems)) {
        return;
      }
      bloc.add(const LoadMoreCatalogEvent(pluginId: 'a', catalogId: 'c'));
      await settle();
    }
  }

  test(
      'plain-array plugin: a load-more that adds nothing new stops the row '
      'instead of paging forever', () async {
    await start();
    final bloc = DiscoveryBloc(repo);
    bloc.add(const LoadCatalogEvent(pluginId: 'a', catalogId: 'c'));
    await settle();
    final first = bloc.state as DiscoveryLoaded;
    expect(first.items.length, 20);
    expect(first.hasMore, isTrue);

    await scrollToEnd(bloc);

    final last = bloc.state as DiscoveryLoaded;
    // Without the fix: one GetCatalog per rebuild round (41 requests), the
    // same 20 cards on screen, currentPage kept climbing and hasMore still
    // true — the loading card never disappears.
    expect(last.items.length, 20, reason: 'nothing new was ever added');
    expect(client.pages, [1, 2]);
    expect(last.currentPage, 1);
    expect(last.hasMore, isFalse);
    expect(last.isLoadingMore, isFalse);
    expect(canAutoLoadMore(last, cap: kHomeRowMaxItems), isFalse);
    await bloc.close();
  });

  test('a plugin that paginates honestly still fills the row up to the cap',
      () async {
    await start(paginates: true);
    final bloc = DiscoveryBloc(repo);
    bloc.add(const LoadCatalogEvent(pluginId: 'a', catalogId: 'c'));
    await settle();

    await scrollToEnd(bloc);

    final last = bloc.state as DiscoveryLoaded;
    expect(last.items.length, kHomeRowMaxItems);
    expect(client.pages, [1, 2, 3]);
    expect(last.currentPage, 3);
    expect(canAutoLoadMore(last, cap: kHomeRowMaxItems), isFalse);
    await bloc.close();
  });
}
