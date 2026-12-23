import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/cw_progress.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A roll-forward write that doesn't land must not close the current row:
/// MediaRepository.updateProgress answers null on an expired session or a
/// profile locked by another device, and null on any error it could not
/// queue — so deleting there would lose both episodes at once, with the
/// tracker already "cleared" and unable to write anything again.
class _Repo extends MediaRepository {
  _Repo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  final List<String> attempted = [];
  final List<String> persisted = [];
  final List<String> deletes = [];
  final Map<String, List<StreamSource>> streams = {};

  /// How many writes are refused before one lands: 1 is the roll-forward's
  /// next-episode write, so the writes that follow (heartbeat, final save)
  /// still go through.
  int failWrites = 0;

  /// true: the refused write throws instead of answering null.
  bool throwWrite = false;

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: streams[mediaId] ?? const []);

  @override
  Future<ProgressResponse?> updateProgress({
    required String pluginId,
    required String mediaId,
    required Duration position,
    Duration totalDuration = Duration.zero,
    String parentId = '',
    String title = '',
    String showTitle = '',
    String poster = '',
    double rating = 0.0,
    List<String> genres = const [],
    String plot = '',
    int year = 0,
    int seasonNumber = 0,
    int episodeNumber = 0,
    bool queueOffline = true,
    bool replay = false,
  }) async {
    attempted.add(mediaId);
    if (failWrites > 0) {
      failWrites--;
      if (throwWrite) throw const GrpcError.unavailable();
      return null;
    }
    persisted.add(mediaId);
    return ProgressResponse();
  }

  @override
  Future<bool> deleteProgress({
    required String providerID,
    required String playableID,
    bool queueOffline = true,
  }) async {
    deletes.add(playableID);
    return true;
  }
}

CwSnapshot _episode(int index) => CwSnapshot(
      pluginId: 'p',
      cwId: 'e$index',
      parentId: 'show',
      title: 'Ep $index',
      showTitle: 'Serie',
      poster: 'thumb$index',
      episodeList: const ['e0', 'e1', 'e2'],
      episodeIndex: index,
      episodeTitles: const ['Ep 0', 'Ep 1', 'Ep 2'],
      episodeThumbs: const ['thumb0', 'thumb1', 'thumb2'],
      seasonNumbers: const [1, 1, 1],
      episodeNumbers: const [1, 2, 3],
      sourceLabel: 'ITA',
    );

Duration _at(int seconds) => Duration(seconds: seconds);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    repo = _Repo(await SharedPreferences.getInstance());
  });

  ContinueWatchingTracker tracker(CwSnapshot Function() snap) =>
      ContinueWatchingTracker(snapshot: snap, isLive: false, repo: repo);

  group('roll-forward whose write does not land', () {
    test('a refused write (null) keeps the row and keeps saving it', () async {
      repo.failWrites = 1;
      final t = tracker(() => _episode(0));
      await t.maybeClear(position: _at(92), duration: _at(100));
      expect(repo.attempted, ['e1']);
      expect(repo.persisted, isEmpty);
      expect(repo.deletes, isEmpty);
      expect(t.cleared, isFalse);
      // The 15s heartbeat and the _exitPlayer save can still write ep. 1.
      await t.save(position: _at(95), duration: _at(100));
      expect(repo.persisted, ['e0']);
    });

    test('a throwing write keeps the row too', () async {
      repo.failWrites = 1;
      repo.throwWrite = true;
      final t = tracker(() => _episode(0));
      await t.maybeClear(position: _at(92), duration: _at(100));
      expect(repo.attempted, ['e1']);
      expect(repo.deletes, isEmpty);
      expect(t.cleared, isFalse);
      await t.save(position: _at(95), duration: _at(100));
      expect(repo.persisted, ['e0']);
    });

    test('a later tick retries once the write goes through', () async {
      repo.failWrites = 1;
      final t = tracker(() => _episode(0));
      await t.maybeClear(position: _at(92), duration: _at(100));
      await t.maybeClear(position: _at(97), duration: _at(100));
      expect(repo.attempted, ['e1', 'e1']);
      expect(repo.persisted, ['e1']);
      expect(repo.deletes, ['e0']);
      expect(t.cleared, isTrue);
    });

    test('a write that lands still closes the row', () async {
      final t = tracker(() => _episode(0));
      await t.maybeClear(position: _at(92), duration: _at(100));
      expect(repo.attempted, ['e1']);
      expect(repo.persisted, ['e1']);
      expect(repo.deletes, ['e0']);
      expect(t.cleared, isTrue);
      await t.save(position: _at(95), duration: _at(100));
      expect(repo.persisted, ['e1']);
    });
  });
}
