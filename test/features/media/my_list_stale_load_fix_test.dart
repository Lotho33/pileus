import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A GetMyList answer the server has not sent yet, so the load holds on it
/// while a save lands — what happens when a title is hearted while the home
/// screen's refresh() is still in flight.
class _HeldGetClient implements MediaGrpcClient {
  final List<Completer<MyListResponse>> pending = [];
  List<MyListItem> stored = [];

  @override
  Future<MyListResponse> getMyList(MyListRequest request) {
    final c = Completer<MyListResponse>();
    pending.add(c);
    return c.future;
  }

  @override
  Future<SetMyListItemResponse> setMyListItem(
      SetMyListItemRequest request) async {
    final it = request.item;
    stored = [
      for (final s in stored)
        if (!(s.pluginId == it.pluginId && s.mediaId == it.mediaId)) s
    ];
    if (request.inList) stored = [it, ...stored];
    return SetMyListItemResponse(ok: true);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MyListItem _item(String plugin, String id) => MyListItem(
    pluginId: plugin, mediaId: id, title: id.toUpperCase(), mediaType: 'movie');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _HeldGetClient client;
  final list = MyList.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    client = _HeldGetClient();
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    getIt.registerSingleton<MediaRepository>(
        MediaRepository(prefs, getIt<AuthInterceptor>()));
    list.resetForTest();
  });

  tearDown(() async => getIt.reset());

  test('a save that lands while GetMyList is in flight survives the answer',
      () async {
    final loading = list.refresh();
    expect(client.pending, hasLength(1));

    // The heart flips and mycelium accepts, before the old answer arrives.
    expect(await list.toggle(_item('p', 'a')), isTrue);
    expect(client.stored.map((i) => i.mediaId), ['a']);
    expect(list.contains('p', 'a'), isTrue);

    client.pending.single.complete(MyListResponse(items: [])); // stale
    await loading;

    expect(list.contains('p', 'a'), isTrue);
  });

  test('a removal that lands while GetMyList is in flight survives too',
      () async {
    final filled = list.refresh();
    client.pending[0].complete(MyListResponse(items: [_item('p', 'a')]));
    await filled;
    expect(list.contains('p', 'a'), isTrue);

    final loading = list.refresh();
    await list.toggle(_item('p', 'a')); // remove
    expect(list.contains('p', 'a'), isFalse);

    client.pending[1].complete(MyListResponse(items: [_item('p', 'a')]));
    await loading;

    expect(list.contains('p', 'a'), isFalse);
  });

  test('a save during the FIRST load keeps the titles already in the list',
      () async {
    final loading = list.refresh();
    await list.toggle(_item('p', 'new'));
    client.pending.single
        .complete(MyListResponse(items: [_item('p', 'v1'), _item('p', 'v2')]));
    await loading;

    expect(list.items.map((i) => i.mediaId), ['new', 'v1', 'v2']);
  });

  test('a change already in the answer is not doubled, nor replayed later',
      () async {
    final first = list.refresh();
    await list.toggle(_item('p', 'a'));
    client.pending[0].complete(MyListResponse(items: [_item('p', 'a')]));
    await first;
    expect(list.items.map((i) => i.mediaId), ['a']);

    // Removed from another device since: the next load is the truth.
    final second = list.refresh();
    client.pending[1].complete(MyListResponse(items: []));
    await second;
    expect(list.items, isEmpty);
  });

  test('an answer with no change in flight still fills the list', () async {
    final loading = list.refresh();
    client.pending.single.complete(MyListResponse(items: [_item('p', 'a')]));
    await loading;
    expect(list.contains('p', 'a'), isTrue);
  });
}
