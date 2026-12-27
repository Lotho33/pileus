import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Two loads in flight at once, answered by hand: the first is the profile
/// just left, the second the active one — so the app switches profile while
/// the first GetMyList is still unanswered.
class _HeldRepo extends MediaRepository {
  _HeldRepo(super.prefs, super.auth);

  final List<Completer<List<MyListItem>>> myList = [];
  final List<Completer<List<Playlist>>> playlists = [];

  @override
  Future<List<MyListItem>> getMyList() {
    final c = Completer<List<MyListItem>>();
    myList.add(c);
    return c.future;
  }

  @override
  Future<List<Playlist>> getPlaylists() {
    final c = Completer<List<Playlist>>();
    playlists.add(c);
    return c.future;
  }
}

MyListItem _item(String id) =>
    MyListItem(pluginId: 'p', mediaId: id, title: id.toUpperCase());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final list = MyList.instance;
  final playlists = AudioPlaylists.instance;
  late _HeldRepo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    repo = _HeldRepo(prefs, getIt<AuthInterceptor>());
    getIt.registerSingleton<MediaRepository>(repo);
    list.resetForTest();
    playlists.resetForTest();
  });

  tearDown(() => getIt.reset());

  test('a late UNIMPLEMENTED from the profile just left leaves it on',
      () async {
    final anna = list.refresh();
    expect(repo.myList, hasLength(1));

    getIt<AuthInterceptor>().setCredentials('jwt', 'bruno');
    final bruno = list.refresh();
    expect(repo.myList, hasLength(2));

    repo.myList[1].complete([_item('b')]);
    await bruno;
    expect(list.supported, isTrue);
    expect(list.items.map((i) => i.mediaId), ['b']);

    repo.myList[0].completeError(const GrpcError.unimplemented());
    await anna;

    expect(list.supported, isTrue);
    expect(list.items.map((i) => i.mediaId), ['b']);
  });

  test('a late failure from the profile just left is not reported for the '
      'active one', () async {
    final anna = list.refresh();
    getIt<AuthInterceptor>().setCredentials('jwt', 'bruno');
    final bruno = list.refresh();

    repo.myList[1].complete([_item('b')]);
    await bruno;
    expect(list.failed, isFalse);

    repo.myList[0].completeError(const GrpcError.unavailable());
    await anna;

    expect(list.failed, isFalse);
    expect(list.items.map((i) => i.mediaId), ['b']);
  });

  test('a late UNIMPLEMENTED from the profile just left does not turn audio '
      'playlists off', () async {
    final anna = playlists.refresh();
    expect(repo.playlists, hasLength(1));

    getIt<AuthInterceptor>().setCredentials('jwt', 'bruno');
    final bruno = playlists.refresh();
    expect(repo.playlists, hasLength(2));

    repo.playlists[1].complete([]);
    await bruno;
    expect(playlists.supported, isTrue);

    repo.playlists[0].completeError(const GrpcError.unimplemented());
    await anna;

    expect(playlists.supported, isTrue);
  });
}