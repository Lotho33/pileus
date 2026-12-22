import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/episode_prefetch.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The four playback screens. Each one owns an [EpisodePrefetcher] and has to
/// drop it when the screen goes away: the chain `_start()` already began
/// (getStreams → resolveStream → getDetails, up to ~50s combined) would keep
/// talking to the server for a player that no longer exists, right after
/// dispose() released this device's playback lease.
const _screenFiles = [
  'lib/features/player/presentation/playback_screen/view.dart',
  'lib/web/web_playback_screen.dart',
  'lib/mobile/mobile_playback_screen.dart',
  'lib/desktop/desktop_playback_screen.dart',
];

final List<StreamSource> _sources = <StreamSource>[
  StreamSource(id: 's1', label: 'ITA'),
];

/// Repo whose resolveStream never answers with a result: the chain parks
/// inside it until the next event or the 25s timeout — the window [clear] has
/// to close. getStreams can be gated too, to park the chain before it ever
/// opens a stream.
class _Repo extends MediaRepository {
  _Repo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  final resolveStreams = StreamController<ResolveStreamEvent>();
  Completer<StreamsResponse>? streamsGate;

  int streamsCalls = 0;
  int resolveCalls = 0;
  int detailsCalls = 0;
  bool resolveCancelled = false;

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) {
    streamsCalls++;
    return streamsGate?.future ??
        Future.value(StreamsResponse(sources: _sources));
  }

  @override
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
      {double startPositionSec = 0, bool takeOver = false}) {
    resolveCalls++;
    resolveStreams.onCancel = () => resolveCancelled = true;
    return resolveStreams.stream;
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
      {bool urgent = false, bool fresh = false}) async {
    detailsCalls++;
    return DetailsResponse();
  }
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

  // Past kPrefetchThreshold on a 1000s episode: e1 is the next of the season.
  void tick() => prefetcher.maybeStartInSeason(
        position: const Duration(seconds: 900),
        duration: const Duration(seconds: 1000),
        episodeList: const ['e0', 'e1', 'e2'],
        episodeTitles: const ['Ep 0', 'Ep 1'],
        episodeIndex: 0,
        currentSourceLabel: 'ITA',
      );

  test('clear() drops the resolveStream still in flight', () async {
    tick();
    await pumpEventQueue();
    expect(repo.resolveCalls, 1);

    // A progress event with no result keeps the chain parked on the stream.
    repo.resolveStreams.add(ResolveStreamEvent());
    await pumpEventQueue();
    expect(repo.resolveCalls, 1);

    // What every player screen's dispose() now does on the way out.
    prefetcher.clear();
    await pumpEventQueue();

    expect(repo.resolveCancelled, isTrue,
        reason: 'clear() must cancel the in-flight resolveStream instead of '
            'leaving the gRPC stream (and the server-side resolve behind it) '
            'open until its next event or the 25s timeout');
    expect(prefetcher.isBusy, isFalse);
    expect(prefetcher.cached, isNull);
    expect(repo.detailsCalls, 0);
  });

  test('a prefetch parked on getStreams opens nothing after clear()', () async {
    repo.streamsGate = Completer<StreamsResponse>();
    tick();
    await pumpEventQueue();
    expect(repo.streamsCalls, 1);

    prefetcher.clear();
    repo.streamsGate!.complete(StreamsResponse(sources: _sources));
    await pumpEventQueue();

    expect(repo.resolveCalls, 0);
    expect(repo.detailsCalls, 0);
    expect(prefetcher.cached, isNull);
    expect(prefetcher.isBusy, isFalse);
  });

  // No widget test here on purpose: all four screens build their engine with
  // the PlayerEngine.create() factory (ExoPlayer/mpv), which is not injectable,
  // so none of them can be pumped in a test. This guards the one line each
  // dispose() has to carry — the call itself is covered by the two tests above.
  test('every playback screen clears its prefetcher in dispose()', () {
    for (final path in _screenFiles) {
      final src = File(path).readAsStringSync();
      final start = src.indexOf('void dispose()');
      expect(start, greaterThan(-1), reason: '$path: no dispose()');
      final end = src.indexOf('super.dispose();', start);
      expect(end, greaterThan(start),
          reason: '$path: dispose() never reaches super.dispose()');
      expect(src.substring(start, end), contains('_prefetcher.clear()'),
          reason: '$path: dispose() must clear the prefetcher, or its '
              'in-flight chain keeps resolving after the player closed');
    }
  });
}
