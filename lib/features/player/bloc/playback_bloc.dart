import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/grpc/clients/media_client.dart'
    show ResolveResponse, StreamSource;
import '../../../core/grpc/grpc_errors.dart';
import '../../../core/utils/metrics.dart';
import '../../../core/utils/perf_log.dart';
import '../../../features/media/data/media_repository.dart';
import '../playback_episode_list.dart';
import '../source_preference.dart';
import 'playback_event.dart';
import 'playback_state.dart';

const _retryDelays = [
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 10)
];
const _resolveStreamTimeout = Duration(seconds: 30);
const _replacementTimeout = Duration(seconds: 15);

class PlaybackBloc extends Bloc<PlaybackEvent, PlaybackState> {
  final MediaRepository _repo;
  final void Function()? onSessionExpired;
  final void Function()? onProfileLocked;

  PlaybackBloc(this._repo, {this.onSessionExpired, this.onProfileLocked})
      : super(const PlaybackInitial()) {
    // One bloc per player screen: its creation is the Play, unless a tap
    // site already started the clock while it fetched the sources.
    Metrics.playBegin(join: true);
    on<InitializeVideoEvent>(_onInitialize);
    on<SelectStreamEvent>(_onSelectStream);
    on<UseDirectUrlEvent>(_onUseDirectUrl);
  }

  void _onUseDirectUrl(UseDirectUrlEvent event, Emitter<PlaybackState> emit) {
    perf('bloc: UseDirectUrlEvent → PlaybackReady (no resolve, '
        'format=${event.format.name})');
    emit(PlaybackReady(
        resolvedUrl: event.url,
        httpHeaders: event.httpHeaders,
        format: event.format));
    Metrics.playReady();
  }

  @override
  Future<void> close() {
    Metrics.playAbandon();
    return super.close();
  }

  Future<void> _onInitialize(
      InitializeVideoEvent event, Emitter<PlaybackState> emit) async {
    perf('bloc: InitializeVideoEvent → getStreams(${event.mediaId})');
    emit(const FetchingStreams());
    try {
      final sw = Stopwatch()..start();
      final response = await _repo.getStreams(event.pluginId, event.mediaId);
      Metrics.record(Metrics.sources, sw.elapsedMilliseconds);
      perf('bloc: getStreams done (${response.sources.length} sources)');
      if (response.sources.isEmpty) {
        emit(const PlaybackFailed('Nessuna sorgente disponibile.'));
        return;
      }
      // The one source-choice rule (source_preference.dart), shared with
      // every other Play entry point and the stream warm-up.
      final source = choosePlaySource(response.sources,
          explicitLabel: event.preferredLabel,
          pluginId: event.pluginId,
          seriesId: event.seriesId)!;
      add(SelectStreamEvent(
          pluginId: event.pluginId,
          streamId: source.id,
          startPositionSec: event.startPositionSec,
          takeOver: event.takeOver));
    } catch (e) {
      if (isUnauthenticated(e)) {
        onSessionExpired?.call();
        // Still emit a terminal state: if the session-expired handler
        // doesn't navigate away (null, or a race), the screen would
        // otherwise sit on FetchingStreams — an infinite spinner.
        emit(const PlaybackFailed('Sessione scaduta. Riprova ad accedere.'));
        return;
      }
      if (isProfileLocked(e)) {
        onProfileLocked?.call();
        emit(PlaybackFailed(grpcMessage(e)));
        return;
      }
      emit(PlaybackFailed(grpcMessage(e)));
    }
  }

  /// The version to play when a stored stream id doesn't resolve: the title
  /// is asked for its versions again, by its own id, and the usual rule
  /// chooses. [known] is false when that couldn't be asked. No source when
  /// the title still lists the stored one: a real failure, and moving to
  /// another language by itself would be a surprise.
  Future<({bool known, StreamSource? source})> _replacementFor(
      SelectStreamEvent event, ResumeOf of) async {
    try {
      var item = '';
      if (of.parentId.isNotEmpty) {
        final target = episodeMatchKey(of.title);
        final eps = await resolvePlaybackEpisodes(_repo,
                pluginId: event.pluginId,
                parentId: of.parentId,
                target: target,
                seasonNumber: of.seasonNumber,
                cancelled: () => isClosed) ??
            const [];
        final i = matchPlaybackEpisode(eps,
            currentId: event.streamId, target: target);
        if (i >= 0) item = eps[i].id;
      } else {
        // A row knows only the stream of a movie: the plugin says which.
        item = (await _repo.getDetails(event.pluginId, event.streamId)).item.id;
        if (item == event.streamId) item = ''; // it only gave it back
      }
      if (item.isEmpty) return (known: true, source: null);
      final sources = (await _repo.getStreams(event.pluginId, item)).sources;
      if (sources.isEmpty || sources.any((s) => s.id == event.streamId)) {
        return (known: true, source: null);
      }
      return (
        known: true,
        source: choosePlaySource(sources,
            pluginId: event.pluginId, seriesId: of.parentId)
      );
    } catch (_) {
      return (known: false, source: null);
    }
  }

  /// True when another version is on its way in place of [event]'s.
  Future<bool> _fallBack(SelectStreamEvent event, ResumeOf of) async {
    final r = await _replacementFor(event, of).timeout(_replacementTimeout,
        onTimeout: () => (known: false, source: null));
    if (r.known) _resumeChecked = true;
    final source = r.source;
    if (source == null || isClosed) return false;
    perf('bloc: stored stream gone → ${source.id}');
    add(SelectStreamEvent(
        pluginId: event.pluginId,
        streamId: source.id,
        startPositionSec: event.startPositionSec,
        takeOver: event.takeOver,
        sourceLabel: source.label,
        // A series' row is replaced by the server on the next save.
        replaces: of.parentId.isEmpty ? event.streamId : ''));
    return true;
  }

  /// The title has answered about the stored id: not asked again.
  bool _resumeChecked = false;

  Future<void> _onSelectStream(
      SelectStreamEvent event, Emitter<PlaybackState> emit) async {
    perf('bloc: SelectStreamEvent → resolveStream(${event.streamId})');
    emit(const ResolvingMediaStream());
    Object? lastError;
    for (var attempt = 0; attempt <= _retryDelays.length; attempt++) {
      // The previous attempt's resolve or its catch block can straddle a
      // dispose (BlocProvider closes the bloc as soon as the player screen
      // is popped) — check before emitting, not only after the delay below,
      // otherwise a closed-bloc emit throws a StateError here.
      if (isClosed) return;
      if (attempt > 0) {
        emit(PlaybackRetrying(attempt: attempt, of: _retryDelays.length));
        await Future.delayed(_retryDelays[attempt - 1]);
        if (isClosed) return;
      }
      ResolveResponse? resolved;
      final sw = Stopwatch()..start();
      try {
        // Server-streaming: zero or more {progress} updates while the plugin
        // resolves the stream, then exactly one {result} that ends the
        // stream — or the RPC throws instead, if the resolve failed outright
        // (see mycelium-core MYCELIUM_HANDOFF.md). A {progress} with
        // status "error" is informational only (a stage failed but the
        // resolve may still continue via fallback) — it never ends this
        // loop by itself, only a thrown exception or the stream closing does.
        // `.timeout` resets on every event, so a plugin that keeps sending
        // {progress} stays alive; only a hang with zero events (server or
        // plugin stuck, no error ever thrown) trips it, feeding the retry
        // loop below instead of leaving the UI stuck on the spinner forever.
        await for (final streamEvent in _repo
            .resolveStream(event.pluginId, event.streamId,
                startPositionSec: event.startPositionSec,
                takeOver: event.takeOver)
            .timeout(_resolveStreamTimeout)) {
          if (isClosed) return;
          if (streamEvent.hasResult()) {
            resolved = streamEvent.result;
          } else if (streamEvent.hasProgress()) {
            perf('bloc: resolve progress "${streamEvent.progress.message}"'
                ' [${streamEvent.progress.status}]');
            emit(PlaybackResolveProgress(
              message: streamEvent.progress.message,
              status: streamEvent.progress.status,
            ));
          }
        }
      } catch (e) {
        if (isUnauthenticated(e)) {
          onSessionExpired?.call();
          emit(const PlaybackFailed('Sessione scaduta. Riprova ad accedere.'));
          return;
        }
        // FAILED_PRECONDITION means the server has already decided retrying
        // won't help right now — e.g. the profile's single-device lease is
        // held by another device, or a plugin's own explicit precondition
        // failure — and it comes with a message written for the user (see
        // isFailedPrecondition's doc). Burning the usual 2+5+10s retry
        // budget would just repeat the same failure and delay showing that
        // message, so fail immediately instead.
        if (isFailedPrecondition(e)) {
          perf('bloc: PlaybackFailed (FAILED_PRECONDITION, no retry) $e');
          emit(PlaybackFailed(grpcMessage(e)));
          return;
        }
        // ABORTED (contract "One device playing per profile"): this profile
        // is already playing on another device. Unlike FAILED_PRECONDITION,
        // this isn't a dead end — carry enough of this attempt's own
        // request (pluginId/streamId/startPositionSec) for the UI's "Guarda
        // qui" to resolve again with take_over = true, unchanged otherwise.
        if (isPlayingElsewhere(e)) {
          perf('bloc: PlaybackPlayingElsewhere (ABORTED, no retry) $e');
          emit(PlaybackPlayingElsewhere(
            message: grpcMessage(e),
            pluginId: event.pluginId,
            streamId: event.streamId,
            startPositionSec: event.startPositionSec,
          ));
          return;
        }
        // The profile's PIN lease/trust stopped covering this device mid-
        // resolve (see grpc_errors.dart's isProfileLocked doc) — same "don't
        // retry" reasoning as FAILED_PRECONDITION: the retry loop can't fix
        // this, only re-unlocking the profile can, and onProfileLocked
        // already bounces the whole screen back to the picker for that.
        if (isProfileLocked(e)) {
          perf('bloc: PlaybackFailed (profile locked, no retry) $e');
          onProfileLocked?.call();
          emit(PlaybackFailed(grpcMessage(e)));
          return;
        }
        if (kDebugMode) {
          debugPrint('[player] resolveStream attempt $attempt failed: $e');
        }
        lastError = e;
        final of = event.resumeOf;
        if (of != null && !_resumeChecked && !isUnavailable(e)) {
          if (await _fallBack(event, of)) return;
        }
        continue;
      }
      if (resolved == null || resolved.resolvedUrl.isEmpty) {
        // The resolve stream closed cleanly without a {result} — the server /
        // plugin had its say (including any internal fallback, see the
        // comment above) and produced nothing. Unlike a thrown RPC error,
        // replaying the identical request won't change that, so fail now
        // instead of burning the remaining 2+5+10 s retry budget behind a
        // spinner. A genuine transport drop mid-resolve throws instead and is
        // still retried by the catch above.
        perf('bloc: resolve closed with no result (attempt $attempt) '
            '→ PlaybackFailed');
        final of = event.resumeOf;
        if (of != null && !_resumeChecked && await _fallBack(event, of)) return;
        if (isClosed) return;
        emit(const PlaybackFailed('Stream non disponibile: URL non risolto.'));
        return;
      }
      perf('bloc: PlaybackReady (resolve done, attempt $attempt) '
          'isLive=${resolved.isLive}');
      // This attempt only: earlier failed attempts and their back-off
      // delays still count in Metrics.play.
      Metrics.record(Metrics.resolve, sw.elapsedMilliseconds,
          detail: 'attempt $attempt');
      Metrics.playReady();
      emit(PlaybackReady(
        resolvedUrl: resolved.resolvedUrl,
        httpHeaders: resolved.httpHeaders,
        extra: Map<String, String>.from(resolved.extra),
        streamId: event.streamId,
        sourceLabel: event.sourceLabel,
      ));
      // The movie's old row would stay next to the new one, never playing.
      if (event.replaces.isNotEmpty) {
        _repo
            .deleteProgress(
                providerID: event.pluginId, playableID: event.replaces)
            .ignore();
      }
      return;
    }
    if (isClosed) return;
    perf('bloc: PlaybackFailed $lastError');
    emit(PlaybackFailed(grpcMessage(lastError!)));
  }
}
