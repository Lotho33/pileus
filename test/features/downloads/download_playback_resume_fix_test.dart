import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show DownloadInfo;
import 'package:pileus/features/downloads/download_playback.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Regression test for the reported problem: replaying a completed download
/// always restarted at 0. Continue Watching stores, for a film, the *stream
/// id of the source that was playing* (see resume_lookup.dart / view.dart's
/// `_cwId`), while downloadPlaybackExtra only matched `playableID ==
/// info.mediaId` — the movie's own id. The same mismatch hits episodes, whose
/// row carries the episode's stream id too. The details screen ("Riprendi a
/// 25:00") matched both ids, so the Download page silently disagreed.
///
/// _ScriptedMediaRepository — same "subclass, override only what's called"
/// approach as batch_resolve_failure_fix_test.dart.
class _ScriptedMediaRepository extends MediaRepository {
  _ScriptedMediaRepository(super.prefs, super.interceptor);

  /// The server's answer; null means the fetch failed (offline).
  List<ContinueWatchingItem>? server;

  /// The copy of Continue Watching kept on disk.
  List<ContinueWatchingItem>? onDisk;

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      server;

  @override
  List<ContinueWatchingItem>? cachedContinueWatching() => onDisk;
}

DownloadInfo _info({
  String streamId = 'stream-ita',
  String mediaId = 'movie-1',
  String parentId = '',
}) =>
    DownloadInfo(
        pluginId: 'p1',
        streamId: streamId,
        mediaId: mediaId,
        parentId: parentId,
        title: 'Film',
        fileUrl: 'http://srv/f.mkv',
        container: 'mkv');

ContinueWatchingItem _cw({
  required String playableID,
  String parentID = '',
  double progressTime = 1500,
  double totalTime = 5400,
}) =>
    ContinueWatchingItem(
        providerID: 'p1',
        playableID: playableID,
        parentID: parentID,
        title: 'Film',
        poster: '',
        progressTime: progressTime,
        totalTime: totalTime);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ScriptedMediaRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repo = _ScriptedMediaRepository(prefs, AuthInterceptor());
    getIt.registerSingleton<MediaRepository>(repo);
  });

  tearDown(() async {
    await getIt.reset();
  });

  test('a film whose row is keyed on the source resumes from its position',
      () async {
    repo.server = [_cw(playableID: 'stream-ita')];

    final extra = await downloadPlaybackExtra(_info());

    expect(extra['seekTo'], 1500);
  });

  test('control: a row keyed on the movie id still resumes', () async {
    repo.server = [_cw(playableID: 'movie-1')];

    final extra = await downloadPlaybackExtra(_info());

    expect(extra['seekTo'], 1500);
  });

  test('an episode of a series resumes from its own row', () async {
    repo.server = [
      _cw(playableID: 'ep-stream-1', parentID: 'series-1'),
    ];

    final extra = await downloadPlaybackExtra(_info(
      streamId: 'ep-stream-1',
      mediaId: 'ep1',
      parentId: 'series-1',
    ));

    expect(extra['seekTo'], 1500);
  });

  test('a row parked at ~31s is still not a genuine resume point', () async {
    repo.server = [
      _cw(playableID: 'stream-ita', progressTime: 30, totalTime: 0),
    ];

    final extra = await downloadPlaybackExtra(_info());

    expect(extra.containsKey('seekTo'), isFalse);
  });

  test('with the server unreachable the copy on disk answers', () async {
    repo.server = null;
    repo.onDisk = [_cw(playableID: 'stream-ita')];

    final extra =
        await downloadPlaybackExtra(_info(), localPath: '/data/movie-1.mkv');

    expect(extra['directUrl'], '/data/movie-1.mkv');
    expect(extra['seekTo'], 1500);
  });
}
