import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Two saves the server has not answered yet, so the second toggle starts
/// while the first is still in flight — what happens when two titles are
/// hearted one after the other before either RPC returns.
class _Gate {
  _Gate(this.request);
  final SetMyListItemRequest request;
  final Completer<SetMyListItemResponse> completer =
      Completer<SetMyListItemResponse>();
  Future<SetMyListItemResponse> get future => completer.future;

  void accept() => completer.complete(SetMyListItemResponse(ok: true));
}

class _GatedSetClient implements MediaGrpcClient {
  final List<_Gate> pending = [];
  List<MyListItem> stored = [];

  @override
  Future<MyListResponse> getMyList(MyListRequest request) async =>
      MyListResponse(items: stored);

  @override
  Future<SetMyListItemResponse> setMyListItem(SetMyListItemRequest request) {
    final gate = _Gate(request);
    pending.add(gate);
    return gate.future;
  }

  /// Completes pending[i] as the server accepted it.
  void accept(int i) {
    final request = pending[i].request;
    final it = request.item;
    stored = [
      for (final s in stored)
        if (!(s.pluginId == it.pluginId && s.mediaId == it.mediaId)) s
    ];
    if (request.inList) stored = [it, ...stored];
    pending[i].accept();
  }

  void reject(int i, Object error) => pending[i].completer.completeError(error);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MyListItem _item(String plugin, String id) => MyListItem(
    pluginId: plugin, mediaId: id, title: id.toUpperCase(), mediaType: 'movie');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _GatedSetClient client;
  final list = MyList.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    client = _GatedSetClient();
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    getIt.registerSingleton<MediaRepository>(
        MediaRepository(prefs, getIt<AuthInterceptor>()));
    list.resetForTest();
  });

  tearDown(() async => getIt.reset());

  test('a failed toggle leaves a concurrent toggle the server accepted',
      () async {
    await list.refresh();

    final a = list.toggle(_item('p', 'a')); // still in flight
    final b = list.toggle(_item('p', 'b'));
    expect(list.items.map((i) => i.mediaId), ['b', 'a']);

    client.accept(1); // mycelium accepted B
    expect(await b, isTrue);
    client.reject(0, const GrpcError.unknown()); // A failed
    expect(await a, isNull);

    expect(list.contains('p', 'b'), isTrue);
    expect(list.contains('p', 'a'), isFalse);
    expect(list.items.map((i) => i.mediaId), ['b']);
  });

  test('a failed removal brings the title back without losing a later add',
      () async {
    client.stored = [_item('p', 'a')];
    await list.refresh();

    final removal = list.toggle(_item('p', 'a')); // still in flight
    final add = list.toggle(_item('p', 'b'));
    expect(list.contains('p', 'a'), isFalse);

    client.accept(1); // mycelium accepted B
    expect(await add, isTrue);
    client.reject(0, const GrpcError.unavailable()); // removal failed
    expect(await removal, isNull);

    expect(list.contains('p', 'a'), isTrue); // rolled back
    expect(list.contains('p', 'b'), isTrue);
  });
}
