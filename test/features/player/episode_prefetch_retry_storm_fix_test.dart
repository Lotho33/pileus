import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/episode_prefetch.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A position tick calls [EpisodePrefetcher.maybeStartInSeason] every few
/// hundred ms for the whole episode, and `_start()` leaves `_cached == null`
/// whenever the next episode has no source (getStreams empty — which
/// MediaRepository never caches) or its resolveStream fails/closes without a
/// result. Without remembering that attempt, the *same* getStreams +
/// resolveStream pair is re-issued on every remaining tick: hundreds of RPCs
/// to the server/plugin for the last 20% of the episode.
final List<StreamSource> _sources = <StreamSource>[
  StreamSource(id: 's1', label: 'ITA'),
];

class _Repo extends MediaRepository {
  _Repo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  /// getStreams answers with no sources (the plugin isn't ready for this
  /// episode yet).
  bool emptyStreams = false;

  /// resolveStream answers with an event carrying no result.
  bool emptyResolve = false;

  /// resolveStream errors out.
  bool resolveThrows = false;

  int streamsCalls = 0;
  int resolveCalls = 0;

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async {
    streamsCalls++;
    return emptyStreams
        ? StreamsResponse()
        : StreamsResponse(sources: _sources);
  }

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) {
    resolveCalls++;
    if (resolveThrows) return Stream<ResolveStreamEvent>.error(StateError('x'));
    if (emptyResolve) return const Stream<ResolveStreamEvent>.empty();
    return Stream.value(ResolveStreamEvent(
        result: ResolveResponse(resolvedUrl: 'https://x/$streamId')));
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repo repo;
  late EpisodePrefetcher prefetcher;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    repo = _Repo(await SharedPreferences.getInstance());
    prefetcher = EpisodePrefetcher(repo: repo, pluginId: 'p');
  });

  // 20 consecutive ticks past kPrefetchThreshold on a 1000s episode.
  Future<void> ticks(int n) async {
    for (var i = 0; i < n; i++) {
      prefetcher.maybeStartInSeason(
        position: Duration(seconds: 800 + i * 5),
        duration: const Duration(seconds: 1000),
        episodeList: const ['e0', 'e1', 'e2'],
        episodeTitles: const ['Ep 0', 'Ep 1'],
        episodeIndex: 0,
        currentSourceLabel: 'ITA',
      );
      await pumpEventQueue();
    }
  }

  test('empty sources: the next episode is asked once, not every tick',
      () async {
    repo.emptyStreams = true;
    await ticks(20);
    expect(repo.streamsCalls, 1,
        reason: 'a prefetch that found no sources must not be retried on '
            'every position tick (an empty getStreams answer is never cached, '
            'so each retry is a real RPC)');
  });

  test('resolveStream without a result: not retried every tick', () async {
    repo.emptyResolve = true;
    await ticks(20);
    expect(repo.streamsCalls, 1);
    expect(repo.resolveCalls, 1,
        reason: 'a resolveStream that closed with no result must not be '
            're-opened on every position tick');
  });

  test('resolveStream error: not retried every tick', () async {
    repo.resolveThrows = true;
    await ticks(20);
    expect(repo.streamsCalls, 1);
    expect(repo.resolveCalls, 1);
  });

  test('clear() lets the failed episode be warmed again', () async {
    repo.emptyStreams = true;
    await ticks(3);
    expect(repo.streamsCalls, 1);

    // The user switched episodes / the screen was re-created: clear() resets
    // the record of the failed attempt.
    prefetcher.clear();
    repo.emptyStreams = false;
    await ticks(1);

    expect(repo.streamsCalls, 2);
    expect(prefetcher.cached?.mediaId, 'e1');
  });
}
