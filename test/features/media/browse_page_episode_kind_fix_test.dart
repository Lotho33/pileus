// Regression: browsePage() — the only way to a folder's page after the first
// (ListPages._next, lib/features/audio/list_pages.dart) — handed the plugin's
// answer straight to the caller, without rememberEpisodeKinds() that both
// browse() paths call. A long podcast (or a 150-episode series) so showed the
// «Filler»/«Riassunto» word of the meta line (episode_detail_screen.dart) on
// the episodes of page 1 and never on the ones after: they are in the list,
// but the player's next-episode card looks the word up with episodeKindOf(),
// which reads the very map browsePage never filled — and the page is not
// asked for again, so nothing recovers it.
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show BrowseRequest, BrowseResponse, CatalogItem, MediaGrpcClient;
import 'package:pileus/features/audio/list_pages.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/episode_kind.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One page per answer, as a plugin that pages a long show does: the first
/// browse carries no page, the one after carries page 2 (ListPages._next).
class _FakeClient implements MediaGrpcClient {
  final asked = <String>[];

  BrowseResponse _answer(BrowseRequest r) {
    asked.add('${r.pluginId}|${r.page}');
    final id = r.page == 0 ? 'e1' : 'e2';
    return BrowseResponse(
      items: [
        CatalogItem(
            id: id, title: 'Puntata', extra: {'filler': 'filler'}.entries),
      ],
      hasMore: r.page == 0,
    );
  }

  @override
  Future<BrowseResponse> browse(BrowseRequest request) async =>
      _answer(request);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late MediaRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    final auth = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt
      ..registerSingleton<MediaGrpcClient>(client)
      ..registerSingleton<MediaRepository>(repo = MediaRepository(prefs, auth));
  });
  tearDown(getIt.reset);

  test('the first browse answer feeds the episode-kind lookup', () async {
    await repo.browse('p-ctl', 'folder', '', cache: true);
    expect(episodeKindOf('p-ctl', 'e1'), 'Filler');
  });

  test('the page after the first feeds it too', () async {
    final pages = ListPages('p-pages', 'folder');
    await pages.first();
    await pages.next();

    expect(client.asked, ['p-pages|0', 'p-pages|2']);
    expect(pages.items.map((i) => i.id), ['e1', 'e2']);
    expect(episodeKindOf('p-pages', 'e1'), 'Filler');
    expect(episodeKindOf('p-pages', 'e2'), 'Filler');
  });
}
