import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

CatalogItem _item(String id, String title) => CatalogItem(
    id: id, title: title, mediaType: 'music', isDir: false, extra: const []);

CatalogItem _song(int i) => _item('s$i', 'Canzone numero $i');

/// A server with playlists, plus "La mia lista" that can be made to fail.
class _Repo extends MediaRepository {
  _Repo(super.prefs, super.auth);
  final stored = <String, MyListItem>{};
  final lists = <String, Playlist>{};
  bool refuseMyList = false;
  bool refuseSet = false;
  var _n = 0;

  @override
  Future<List<MyListItem>> getMyList() async {
    if (refuseMyList) throw const GrpcError.unavailable();
    return stored.values.toList();
  }

  @override
  Future<void> setInMyList(MyListItem item, {required bool inList}) async {
    if (refuseSet) throw const GrpcError.unavailable();
    inList ? stored[item.mediaId] = item : stored.remove(item.mediaId);
  }

  @override
  Future<List<Playlist>> getPlaylists() async => [
        for (final p in lists.values)
          p.clone()
            ..count = p.items.length
            ..items.clear()
      ];

  @override
  Future<Playlist> savePlaylist(Playlist p, {bool setItems = false}) async {
    if (p.id.isEmpty) {
      final made = p.clone()..id = 'p${_n++}';
      return lists[made.id] = made;
    }
    final now = lists[p.id]!;
    if (p.name.isNotEmpty) now.name = p.name;
    if (setItems) {
      now.items
        ..clear()
        ..addAll(p.items);
    }
    return now;
  }
}

MyListItem _part(String id, List<int> songs, String title) => MyListItem(
    pluginId: 'yt',
    mediaId: '$kPlaylistPrefix$id',
    title: title,
    mediaType: 'music',
    extra: {
      'tracks': jsonEncode(
          [for (final i in songs) AudioTrack.fromItem('yt', _song(i)).toJson()])
    }.entries);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final playlists = AudioPlaylists.instance;
  final list = MyList.instance;
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
    getIt.registerSingleton<AuthInterceptor>(
        AuthInterceptor()..setCredentials('jwt', 'anna'));
    repo = _Repo(prefs, getIt<AuthInterceptor>());
    getIt.registerSingleton<MediaRepository>(repo);
    list.resetForTest();
    playlists.resetForTest();
  });

  tearDown(() => getIt.reset());

  /// Two entries of one old playlist: `a` with two songs, `a#1` with one.
  void keepOldOnes() {
    for (final e in [
      _part('a', [1, 2], 'Vecchia'),
      _part('a#1', [3], '')
    ]) {
      repo.stored[e.mediaId] = e;
    }
  }

  test('a failed "La mia lista" reload does not move the playlist twice',
      () async {
    keepOldOnes();
    await list.refresh();

    // The move works on the server, only its last step (reloading "La mia
    // lista") fails, so the old entries stay in memory: my_list.dart keeps
    // _items when the load fails.
    repo.refuseMyList = true;
    await playlists.refresh();
    expect(repo.lists.length, 1);
    expect(repo.stored, isEmpty);
    expect(list.failed, isTrue);
    expect(list.playlistEntries.length, 2);

    repo.refuseMyList = false;
    await playlists.refresh(); // the user opens the library again
    expect(repo.lists.length, 1);
    expect(repo.lists.values.single.name, 'Vecchia');
    expect(repo.lists.values.single.items.map((i) => i.id), ['s1', 's2', 's3']);
  });

  test('a refused "La mia lista" removal does not create a second playlist',
      () async {
    keepOldOnes();
    await list.refresh();
    repo.refuseSet = true;
    await playlists.refresh(); // the playlist is made, the entries stay
    expect(repo.lists.length, 1);

    repo.refuseSet = false;
    await playlists.refresh();
    await playlists.refresh();
    expect(repo.lists.length, 1);
    expect(repo.lists.values.single.name, 'Vecchia');
    expect(repo.lists.values.single.items.length, 3);
  });
}
