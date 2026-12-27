import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/audio/audio_playlists.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/my_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

CatalogItem _song(int i) => CatalogItem(
    id: 's$i',
    title: 'Canzone numero $i',
    mediaType: 'music',
    isDir: false,
    extra: const []);

/// A server with playlists, storing "La mia lista" in memory.
class _Repo extends MediaRepository {
  _Repo(super.prefs, super.auth);
  final stored = <String, MyListItem>{};
  final lists = <String, Playlist>{};
  var _n = 0;

  @override
  Future<List<MyListItem>> getMyList() async => stored.values.toList();

  @override
  Future<void> setInMyList(MyListItem item, {required bool inList}) async {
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

MyListItem _part(String id, List<int> songs, {String title = ''}) =>
    MyListItem(
        pluginId: 'yt',
        mediaId: '$kPlaylistPrefix$id',
        title: title,
        mediaType: 'music',
        extra: {
          'tracks': jsonEncode([
            for (final i in songs) AudioTrack.fromItem('yt', _song(i)).toJson()
          ])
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
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor()
      ..setCredentials('jwt', 'anna'));
    repo = _Repo(prefs, getIt<AuthInterceptor>());
    getIt.registerSingleton<MediaRepository>(repo);
    list.resetForTest();
    playlists.resetForTest();
  });

  tearDown(() => getIt.reset());

  test('a gap in the #i numbering does not drop that part', () async {
    // The saved numbering is not contiguous: no "Mix#2".
    for (final e in [
      _part('Mix', [1, 2], title: 'Vecchia'),
      _part('Mix#1', [3]),
      _part('Mix#3', [4, 5]),
    ]) {
      repo.stored[e.mediaId] = e;
    }
    await list.refresh();
    await playlists.refresh();

    expect(
        repo.lists.values.single.items.map((i) => i.id),
        ['s1', 's2', 's3', 's4', 's5']);
    expect(repo.stored, isEmpty);
  });

  test('parts go by their number, not by where they are in the list', () async {
    for (final e in [
      _part('Mix#10', [4]),
      _part('Mix#2', [3]),
      _part('Mix', [1, 2], title: 'Vecchia'),
    ]) {
      repo.stored[e.mediaId] = e;
    }
    await list.refresh();
    await playlists.refresh();

    expect(repo.lists.values.single.items.map((i) => i.id),
        ['s1', 's2', 's3', 's4']);
  });

  test('numbering that does not start at #1 keeps its parts', () async {
    for (final e in [
      _part('Mix', [1, 2], title: 'Vecchia'),
      _part('Mix#2', [3])
    ]) {
      repo.stored[e.mediaId] = e;
    }
    await list.refresh();
    await playlists.refresh();

    expect(repo.lists.values.single.items.map((i) => i.id), ['s1', 's2', 's3']);
    expect(repo.stored, isEmpty);
  });

  test('a part with no tracks does not stop the others', () async {
    final bare = MyListItem(
        pluginId: 'yt',
        mediaId: '${kPlaylistPrefix}Mix#1',
        title: '',
        mediaType: 'music');
    for (final e in [_part('Mix', [1, 2], title: 'Vecchia'), bare]) {
      repo.stored[e.mediaId] = e;
    }
    await list.refresh();
    await playlists.refresh();

    expect(repo.lists.values.single.items.map((i) => i.id), ['s1', 's2']);
    expect(repo.stored, isEmpty);
  });
}