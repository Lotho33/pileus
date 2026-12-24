import 'dart:async';

import '../../core/grpc/clients/media_client.dart'
    show DetailsResponse, ResolveStreamEvent;
import '../media/data/media_repository.dart';
import 'player_tuning.dart';

/// A fully resolved next episode, warmed in the background — see
/// [EpisodePrefetcher]. Everything a caller needs to either open it directly
/// (bypassing PlaybackBloc, no spinner) or carry its fresher metadata
/// forward into the currently-tracked episode info once it becomes current.
class PrefetchedEpisode {
  final String mediaId;
  // The source picked for [mediaId] (GetStreams id, carries the language) —
  // what Continue Watching should store for this episode, see
  // PlaybackReady.streamId.
  final String streamId;
  final String resolvedUrl;
  final Map<String, String> httpHeaders;
  final String sourceLabel;
  final String? title;
  final double? rating;
  final int? durationSeconds;
  final int? year;
  final String? skipTimesJson;

  const PrefetchedEpisode({
    required this.mediaId,
    required this.streamId,
    required this.resolvedUrl,
    required this.httpHeaders,
    required this.sourceLabel,
    this.title,
    this.rating,
    this.durationSeconds,
    this.year,
    this.skipTimesJson,
  });
}

/// Best-effort: resolves the next episode's stream (+ its own fresh
/// rating/duration/year/skip markers) ahead of time, once the current one
/// is mostly watched, so switching episodes opens the cached URL directly
/// instead of cold-resolving (getStreams + resolveStream, which on a slow
/// plugin is several seconds spent staring at a spinner right when the
/// episode you were watching just ended).
///
/// Backend-agnostic — this only ever talks to [MediaRepository], never a
/// player engine/video element, so all four platform screens can share one
/// implementation instead of each keeping a hand-copied algorithm (and,
/// before this was extracted, one algorithm subtly missing the rating/
/// duration/year fields the others carried — see desktop_playback_screen.
/// dart's history for the continue-watching staleness bug that caused).
///
/// Any failure here is silent — the actual switch just falls back to a cold
/// resolve, exactly as if prefetch had never started.
class EpisodePrefetcher {
  final MediaRepository repo;
  final String pluginId;

  EpisodePrefetcher({required this.repo, required this.pluginId});

  bool _busy = false;
  // Guards against a stale in-flight prefetch (its getStreams/resolveStream/
  // getDetails chain can take up to ~50s combined) overwriting a fresher
  // one, or landing after [clear] already dropped it (e.g. the user hit
  // "previous" instead of letting the prefetched "next" land).
  int _generation = 0;
  PrefetchedEpisode? _cached;
  // The resolveStream still in flight, plus what _start() waits on, so
  // [clear] can drop it now instead of leaving the gRPC stream (and the
  // server-side resolve/proxy it started) open until its next event or the
  // 25s timeout — a player that already closed must not keep working.
  StreamSubscription<ResolveStreamEvent>? _resolveSub;
  Completer<void>? _resolveDone;
  // The next-episode id whose prefetch already came back empty or failed.
  // _start() runs on every position tick, and a plugin with no sources for
  // this episode answers an empty getStreams — which MediaRepository never
  // caches — so without this the same getStreams + resolveStream pair would
  // be re-sent once per tick for the rest of the current episode. Only
  // [clear] (an actual episode switch / dispose) forgets it.
  String? _failedMediaId;

  bool get isBusy => _busy;
  PrefetchedEpisode? get cached => _cached;

  /// Call on every position tick while a (non-live) episode is playing.
  /// Starts the background prefetch once [position]/[duration] crosses
  /// [kPrefetchThreshold], unless one is already running or already cached
  /// for [nextEpisodeId]. No-ops below [kMinDurationForEndOfEpisodeLogicSec]
  /// — too short for prefetch to be worth the extra plugin calls.
  void maybeStart({
    required Duration position,
    required Duration duration,
    required String? nextEpisodeId,
    required String currentSourceLabel,
    String? nextEpisodeFallbackTitle,
  }) {
    if (_busy || nextEpisodeId == null) return;
    if (_cached?.mediaId == nextEpisodeId) return;
    if (_failedMediaId == nextEpisodeId) return;
    if (duration.inSeconds <= kMinDurationForEndOfEpisodeLogicSec) return;
    if (position.inSeconds / duration.inSeconds < kPrefetchThreshold) return;
    _start(nextEpisodeId, nextEpisodeFallbackTitle, currentSourceLabel);
  }

  /// [maybeStart] for the episode after [episodeIndex] in the season the
  /// player holds — same-season only (a season-boundary next still resolves
  /// cold: rarer, and finding it needs its own browse). The shape all four
  /// players call it with.
  void maybeStartInSeason({
    required Duration position,
    required Duration duration,
    required List<String> episodeList,
    required List<String> episodeTitles,
    required int episodeIndex,
    required String currentSourceLabel,
  }) {
    final next = episodeIndex + 1;
    maybeStart(
      position: position,
      duration: duration,
      nextEpisodeId: next < episodeList.length ? episodeList[next] : null,
      currentSourceLabel: currentSourceLabel,
      nextEpisodeFallbackTitle:
          next < episodeTitles.length ? episodeTitles[next] : null,
    );
  }

  Future<void> _start(
    String nextId,
    String? fallbackTitle,
    String currentSourceLabel,
  ) async {
    final generation = ++_generation;
    _busy = true;
    // Set on every way out that leaves nothing cached, so the next tick's
    // maybeStart() does not start this chain again (see [_failedMediaId]).
    var failed = false;
    try {
      final streamsRes = await repo
          .getStreams(pluginId, nextId)
          .timeout(kPrefetchGetStreamsTimeout);
      if (generation != _generation) return;
      final sources = streamsRes.sources;
      final match = (currentSourceLabel.isEmpty
              ? null
              : sources
                  .where((s) =>
                      s.label.toLowerCase() == currentSourceLabel.toLowerCase())
                  .firstOrNull) ??
          (sources.isNotEmpty ? sources.first : null);
      if (match == null) {
        failed = true;
        return;
      }

      String? resolvedUrl;
      Map<String, String> httpHeaders = const {};
      String? skipTimesJson;
      // Kept as a subscription rather than `await for` so [clear] can cancel
      // it mid-flight (see the fields' doc).
      final done = _resolveDone = Completer<void>();
      _resolveSub = repo
          .resolveStream(pluginId, match.id)
          .timeout(kPrefetchResolveTimeout)
          .listen(
        (ev) {
          if (!ev.hasResult()) return;
          resolvedUrl = ev.result.resolvedUrl;
          httpHeaders = ev.result.httpHeaders;
          skipTimesJson = ev.result.extra['skip_times'];
          if (!done.isCompleted) done.complete();
        },
        onError: (Object _) {
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );
      await done.future;
      await _resolveSub?.cancel();
      _resolveSub = null;
      _resolveDone = null;
      // Copied out: the listener writes it, so flow analysis won't promote it.
      final url = resolvedUrl;
      if (generation != _generation) return;
      if (url == null || url.isEmpty) {
        failed = true;
        return;
      }

      DetailsResponse? details;
      try {
        details = await repo
            .getDetails(pluginId, nextId)
            .timeout(kPrefetchGetDetailsTimeout);
      } catch (_) {
        // metadata is a bonus — a resolved stream with no fresh
        // rating/duration/year is still a win over cold-resolving later.
        // Already catches a timeout too, not just a thrown error.
      }
      if (generation != _generation) return;

      final ep =
          (details != null && details.hasEpisode()) ? details.episode : null;
      _cached = PrefetchedEpisode(
        mediaId: nextId,
        streamId: match.id,
        resolvedUrl: url,
        httpHeaders: httpHeaders,
        sourceLabel: match.label,
        title: (details != null && details.item.title.isNotEmpty)
            ? details.item.title
            : fallbackTitle,
        rating: (ep != null && ep.vote > 0) ? ep.vote : null,
        durationSeconds: (ep != null && ep.duration > 0) ? ep.duration * 60 : null,
        year: (details != null && details.item.year > 0) ? details.item.year : null,
        skipTimesJson: skipTimesJson,
      );
    } catch (_) {
      // ignore — falls back to a cold resolve when actually switching
      failed = true;
    } finally {
      if (generation == _generation) {
        _busy = false;
        if (failed) _failedMediaId = nextId;
      }
    }
  }

  /// Invalidates any prefetch in flight or already cached — call whenever
  /// the episode actually being switched to isn't [cached] (so its result,
  /// once it lands, doesn't get treated as still current), and once
  /// [cached] has actually been consumed by opening it.
  void clear() {
    _generation++;
    _busy = false;
    _cached = null;
    _failedMediaId = null;
    final sub = _resolveSub;
    final done = _resolveDone;
    _resolveSub = null;
    _resolveDone = null;
    // Completing the waiter too: cancelling alone would park _start() on a
    // future that can never complete any more.
    sub?.cancel();
    if (done != null && !done.isCompleted) done.complete();
  }
}
