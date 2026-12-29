import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/motion.dart';
import '../core/app_lifecycle.dart';
import '../core/di/injection.dart';
import '../core/grpc/clients/media_client.dart'
    show DetailsResponse, StreamSource;
import '../core/grpc/grpc_errors.dart' show grpcMessage;
import '../core/perf_profile.dart';
import '../core/theme/app_theme.dart';
import '../features/media/bloc/plugin_bloc.dart';
import '../features/media/data/media_repository.dart';
import '../features/player/source_tree_list.dart';
import '../features/player/autoplay.dart';
import '../features/player/player_info.dart';
import '../features/player/presentation/widgets/player_info_panel.dart';
import '../features/player/bloc/playback_bloc.dart';
import '../features/player/bloc/playback_event.dart';
import '../features/player/bloc/playback_state.dart';
import '../features/player/engine/playback_speed.dart';
import '../features/player/engine/player_engine.dart';
import '../features/player/episode_poster.dart';
import '../features/player/episode_nav.dart' show stepToAdjacentSeason;
import '../features/player/player_languages.dart';
import '../features/player/episode_prefetch.dart';
import '../features/player/live_stall_watchdog.dart';
import '../features/player/playback_auto_retry.dart';
import '../features/player/models/playback_args.dart';
import '../features/player/models/skip_interval.dart';
import '../core/utils/metrics.dart';
import '../core/utils/perf_log.dart';
import '../features/player/next_episode_countdown.dart';
import '../features/player/player_tuning.dart';
import '../features/player/progress_heartbeat.dart';
import '../features/player/resume_seek.dart' show resolveStartPositionSec;
import '../features/media/episode_kind.dart';
import '../features/player/playback_episode_list.dart';
import '../features/player/still_watching.dart';
import '../features/player/presentation/widgets/player_audio_artwork.dart';
import '../features/player/presentation/widgets/player_seek_bar.dart';
import '../features/player/presentation/widgets/pointer_next_episode_banner.dart';
import '../features/player/presentation/widgets/pointer_skip_button.dart';
import '../features/player/profile_lease_conflict.dart';
import '../features/player/source_continuity.dart';
import '../core/pip.dart';
import '../features/audio/audio_controller.dart';
import '../features/player/live_failover.dart';
import '../features/player/source_preference.dart';
import '../features/settings/data/autoplay_options.dart';
import '../features/settings/data/settings_repository.dart';
import '../features/remote/remote_cast.dart';
import '../shared/player/playback_progress.dart';
import '../shared/player/player_loading_backdrop.dart';
import '../shared/utils/tap_guard.dart';

/// Touch player for the mobile flavor. Landscape-locked while mounted;
/// reuses [PlaybackBloc] (stream fetch + resolve) and [PlayerEngine]
/// (ExoPlayer) unchanged — only the controls are mobile-native.
class MobilePlaybackScreen extends StatelessWidget {
  final String pluginId;
  final String mediaId;
  final Map<String, dynamic>? extra;

  const MobilePlaybackScreen({
    super.key,
    required this.pluginId,
    required this.mediaId,
    this.extra,
  });

  @override
  Widget build(BuildContext context) {
    final args =
        PlaybackArgs.fromExtra(extra, pluginId: pluginId, mediaId: mediaId);
    return BlocProvider(
      create: (_) {
        final bloc = getIt<PlaybackBloc>();
        final directUrl = args.directUrl;
        final direct = args.directStreamId;
        final startPositionSec =
            resolveStartPositionSec(isLive: args.isLive, seekTo: args.seekTo);
        if (directUrl != null && directUrl.isNotEmpty) {
          bloc.add(UseDirectUrlEvent(
              url: directUrl,
              httpHeaders: args.directUrlHeaders,
              format: args.directUrlFormat));
        } else if (direct != null && direct.isNotEmpty) {
          bloc.add(SelectStreamEvent(
              pluginId: pluginId,
              streamId: direct,
              resumeOf: args.resumeOf,
              startPositionSec: startPositionSec,
              takeOver: args.takeOver));
        } else {
          bloc.add(InitializeVideoEvent(
            pluginId: pluginId,
            mediaId: mediaId,
            preferredLabel: args.sourceLabel,
            seriesId: args.parentId,
            startPositionSec: startPositionSec,
            takeOver: args.takeOver,
          ));
        }
        return bloc;
      },
      child:
          _MobilePlayerView(pluginId: pluginId, mediaId: mediaId, args: args),
    );
  }
}

class _MobilePlayerView extends StatefulWidget {
  final String pluginId;
  final String mediaId;
  final PlaybackArgs args;
  const _MobilePlayerView({
    required this.pluginId,
    required this.mediaId,
    required this.args,
  });

  @override
  State<_MobilePlayerView> createState() => _MobilePlayerViewState();
}

class _MobilePlayerViewState extends State<_MobilePlayerView> {
  late final PlayerEngine _engine;
  late final SettingsRepository _settings;
  // Not `final`: switching to the next episode in-place rebuilds this
  // around the new episode's mediaId/args (see _resolveEpisodeAt) instead
  // of tearing down and recreating the whole screen.
  late PlaybackProgress _progress;
  // widget.args plus whatever series metadata the screen backfills itself
  // (_resolveSeriesMetaIfMissing) — the base every _currentArgs() is built
  // from, so Continue Watching gets the series' id/name/plot even from a
  // launch path that didn't carry them.
  late PlaybackArgs _baseArgs = widget.args;

  bool _controlsVisible = true;
  bool _opened = false;
  // First frame decoded AND (if applicable) the resume seek confirmed
  // landed — see _onEngine's own gate and kResumeCoverSafetyTimeout's doc.
  // Mirrors desktop's identically-named field.
  bool _started = false;
  bool _lastPlaying = false;
  bool _wakelockOn = false; // toggled only on a play/pause transition
  bool _lastBuffering = false;
  String? _playbackError;
  // Non-null shows _TakeoverOverlay instead of every other overlay —
  // contract "One device playing per profile", either the pre-play ABORTED
  // prompt (PlaybackPlayingElsewhere, "Guarda qui") or a mid-playback
  // take-over (_onPlaybackTakenOver, "Riprendi qui"). Never auto-dismissed
  // or retried — only the user's own tap on either button clears it.
  _TakeoverPrompt? _takeoverPrompt;
  final _stillWatching = StillWatchingGuard();
  Timer? _hideTimer;
  final _errorGrace = ErrorGrace();
  final _autoRetry = PlaybackAutoRetry();
  // Set by an error that stopped a title while it was playing: only then is it
  // reopened by itself (never one the user had paused, see _onEngineError).
  bool _interrupted = false;
  bool _wasPlaying = false;
  DateTime? _stoppedAt;
  late final _heartbeat = ProgressHeartbeat(
      isLive: widget.args.isLive, onSave: _saveProgressGuarded);
  // Backstop for _started's own resume-confirmation gate (see _onEngine) —
  // re-armed on every open, cancelled the moment _started flips on its own.
  Timer? _resumeCoverSafetyTimer;
  // Built once — a plain reference in build() so an engine tick (4×/s)
  // never reconciles the platform video surface.
  Widget? _videoView;

  // ── Episode navigation (mutable during the session) ───────────────────────
  // Mirrors the TV player's own episode-nav state (playback_screen/view.dart)
  // — kept separate from widget.args so switching episodes doesn't need a
  // new route/screen instance.
  late int _curEpisodeIndex;
  late int _curSeasonIndex;
  late String _curMediaId;
  // The stream (source) id actually playing — GetStreams' per-source id,
  // which carries the language. Continue Watching stores this, not the bare
  // _curMediaId, so a resume re-resolves the same source/language (see
  // source_continuity.dart). Null until known (a launch that only had a
  // media id learns it from PlaybackReady.streamId).
  String? _curStreamId;
  // Live with several nodes: on a failure that won't recover, move to the
  // next node instead of the error page (live_failover.dart).
  LiveFailover? _liveFailover;
  late String _curSourceLabel;
  late String? _curTitle;
  // The first frame of this player has been seen — from then on a loading
  // cover is an episode switch, not the resume the screen was opened for.
  bool _startedOnce = false;
  late List<String> _curEpisodeList;
  late List<String> _curEpisodeTitles;
  // Parallel to _curEpisodeList — see PlaybackArgs.episodeThumbs and
  // episode_poster.dart's posterForEpisode(). This (not a per-episode
  // getDetails().item.posterUrl fetch, which used to leave _curPoster stuck
  // dragging the very first episode's poster forward forever whenever a
  // later episode's own GetDetails had no posterUrl — the Continue Watching
  // poster bug) is now the source of truth for "what's this episode's
  // cover".
  late List<String> _curEpisodeThumbs;
  // Parallel to _curEpisodeList — the real "S{x} · E{y}" numbers, not the
  // list index. See PlaybackArgs.episodeNumbers/seasonNumbers and
  // episode_poster.dart's numberForEpisode().
  late List<int> _curEpisodeNumbers;
  late List<int> _curSeasonNumbers;
  // The series' season directory ids/labels — what a season crossing needs.
  // widget.args holds the launch values only and a Continue Watching resume
  // carries none (continue_watching_launch.dart), so these start empty on
  // that path and are backfilled by _resolveSeasonsIfMissing.
  late List<String> _curSeasonIds;
  late List<String> _curSeasonLabels;
  // Fresh per-episode rating/duration/year once known — null means "nothing
  // fresher than widget.args yet", so _currentArgs() falls back to the
  // original launch value (see PlaybackArgs.copyWith). Plot is deliberately
  // NOT tracked here: Continue Watching always shows the series' synopsis,
  // never an episode's — see PlaybackArgs.copyWith's doc comment.
  double? _curRating;
  int? _curDurationSeconds;
  int? _curYear;
  bool _resolvingEpisode = false;
  // True from the moment _resolveEpisodeAt commits to switching episode
  // until the new stream is confirmed open (markStarted has run for it).
  // Guards the heartbeat/dispose save and maybeClear against firing in that
  // window — same audit finding as desktop/web/TV: a 15s tick
  // landing while _engine.stop() was still mid-reset, or after _progress had
  // already been reassigned to the new episode but the engine hadn't caught
  // up, wrote the wrong identity/position pairing.
  bool _transitioningEpisode = false;
  bool _autoAdvanced = false;
  // Countdown shown in the closing seconds of an episode; null = hidden.
  int? _nextEpisodeSecs;
  bool _nextEpisodeDismissed = false;

  // ── Skip markers (intro/outro/recap) ─────────────────────────────────────
  // Uses the shared helpers also used by desktop/web
  // (parseSkipTimes/activeSkipInterval, PointerSkipButton) rather than a
  // hand-rolled copy per platform.
  List<SkipInterval> _skipIntervals = const [];
  SkipInterval? _activeSkip;
  bool _skipDismissed = false;
  // The profile's "autoplay" choices; _skipLeft: the seconds counted on
  // «Salta sigla» before it skips by itself.
  late final _autoplay = PlayerAutoplay(getIt<SettingsRepository>(),
      enabled: !widget.args.isLive && !widget.args.isAudio);
  int? _skipLeft;
  // Never actually D-pad-navigated on mobile (touch-only), but PlayerSeekBar
  // requires one — see the seek bar's own build() below for why reusing that
  // widget (instead of a plain Slider) is what draws the colored
  // skip-interval segments.
  final _seekBarFocusNode = FocusNode(canRequestFocus: false);
  StreamSubscription<Duration>? _posSub;
  bool _engineInitialized = false;
  late final int _bufSec;

  // Last real (non-zero) position of the stream playing now — where "Riprova"
  // and the stall watchdog's reopen resume to. Reset on every episode switch.
  // Mirrors the TV player's _lastEnginePos: retrying used to fall back to the
  // screen's *launch* resume point (or 0 after an episode switch), so an
  // error at minute 40 restarted the film from the top.
  Duration _lastPos = Duration.zero;

  // Same reasoning as the TV player's _optimisticSeekTarget: the reported
  // position lags a seek() call, so two quick taps on ±10 would both read the
  // same stale position and collapse into a single step.
  Duration? _optimisticSeekTarget;
  Timer? _optimisticSeekClearTimer;

  // The volume level the PiP window's mute button turned off — null while the
  // audio is on. This screen has no volume control of its own, so the
  // remembered level is also what coming back to fullscreen restores.
  double? _pipMutedVolume;

  // Live AND on-demand, like the TV player since its 2026-10 audit: ExoPlayer
  // can report playing=true (or sit buffering forever) with the position
  // frozen and no exception at all — an HLS live-edge blip, or just a slow
  // segment fetch on a film. Without this, VOD had no automatic recovery:
  // "it buffers, then freezes until I resume by hand". See
  // live_stall_watchdog.dart for the two tiers; VOD gets a longer leash.
  LiveStallWatchdog? _stallWatchdog;

  // ── Next-episode prefetch ──────────────────────────────────────────────────
  // Warmed at kPrefetchThreshold through the current episode (see
  // _onPosition) so advancing doesn't cold-resolve (getStreams +
  // resolveStream, which can take several seconds on a slow plugin) with the
  // screen sitting on a spinner. Engine-agnostic and shared verbatim with
  // desktop/TV/web (episode_prefetch.dart) — a shared implementation,
  // including the generation guard, rather than a hand-copied one per
  // platform.
  late final _prefetcher = EpisodePrefetcher(
      repo: getIt<MediaRepository>(), pluginId: widget.args.epPluginId);

  @override
  void initState() {
    super.initState();
    _stillWatching.attach();
    _settings = getIt<SettingsRepository>();
    Pip.onAction = _onPipAction;
    AudioController.instance.pauseForVideo();
    // A mute set from the window has no undo on this screen: coming back to
    // fullscreen puts the audio on again (see _onPipActive).
    Pip.active.addListener(_onPipActive);
    // Silence the home's 30s plugin-status poll for the whole playback
    // session (battery + mobile data) — same as the TV player.
    getIt<PluginBloc>().pausePolling();
    final launchStream = widget.args.directStreamId;
    if (launchStream != null && launchStream.isNotEmpty) {
      _curStreamId = launchStream;
    }
    if (widget.args.isLive) {
      _liveFailover = LiveFailover(widget.args.liveSources,
          current: _curStreamId ?? widget.mediaId);
    }
    _progress = PlaybackProgress(
        args: widget.args,
        mediaId: _curStreamId ?? widget.mediaId,
        onPlaybackElsewhere: _onPlaybackTakenOver);

    _curEpisodeIndex = widget.args.episodeList.isEmpty
        ? widget.args.episodeIndex
        : widget.args.episodeIndex.clamp(0, widget.args.episodeList.length - 1);
    _curSeasonIndex = widget.args.seasonIndex;
    _curMediaId = widget.mediaId;
    _curSourceLabel = widget.args.sourceLabel;
    _curTitle = widget.args.title;
    _curEpisodeList = widget.args.episodeList;
    _curEpisodeTitles = widget.args.episodeTitles;
    _curEpisodeThumbs = widget.args.episodeThumbs;
    _curEpisodeNumbers = widget.args.episodeNumbers;
    _curSeasonNumbers = widget.args.seasonNumbers;
    _curSeasonIds = widget.args.allSeasonIds;
    _curSeasonLabels = widget.args.allSeasonLabels;

    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

    final chosenSec = widget.args.isLive
        ? _settings.getLiveBufferSec()
        : _settings.getVodBufferSec();
    _bufSec = appliedReserveSec(chosenSec,
        live: widget.args.isLive, lowPower: lowPowerUi);
    perf('mobile: buffer reserve chosen=${chosenSec}s applied=${_bufSec}s');

    _engine = PlayerEngine.create();
    _engine.onError = _onEngineError;
    _engine.onVideoFrozen = _onVideoFrozen;
    _engine.addListener(_onEngine);
    _posSub = _engine.positionStream.listen(_onPosition);
    final live = widget.args.isLive;
    _stallWatchdog = LiveStallWatchdog(
      // Only a stream that is really open, past its first frame and not
      // mid-switch/error/take-over — a user pause reads playing=false and
      // never trips it.
      isHealthy: () =>
          mounted &&
          _opened &&
          _started &&
          !_transitioningEpisode &&
          !_resolvingEpisode &&
          _takeoverPrompt == null &&
          _playbackError == null &&
          !_errorGrace.isActive &&
          _engine.playing,
      isBuffering: () => _engine.buffering,
      onStallTier1: () {
        _engine.pause();
        _engine.play();
      },
      onStallTier2: () {
        if (mounted) _reopenCurrent();
      },
      // Same leashes as the TV player: VOD has no live edge to fall behind,
      // so it waits a bit longer before reopening (which means a real seek
      // back to where it stalled).
      stallThreshold: Duration(seconds: live ? 9 : 15),
      bufferingStallThreshold: Duration(seconds: live ? 18 : 25),
    )..arm();
    // Native controller creation deferred to _ensureEngineInitialized(),
    // called right before the first engine.open() — not here. Mirrors the TV
    // player's own fix for a reported whole-screen freeze on weak hardware:
    // a native player view sitting mounted-but-idle for the whole
    // resolve/spinner window (which can be several seconds on a slow plugin)
    // is worse than not existing yet. buildView() already renders
    // SizedBox.shrink() until initialize() has run.

    // Persist watch progress so Continue Watching stays in sync with the TV
    // (same 15s heartbeat + dispose save the TV player uses). Live has no
    // resume point — and, separately, skips this on purpose even for the
    // single-device-lease heartbeat's sake, see PlaybackProgress's class doc
    // ("Why every screen's 15s heartbeat still skips live streams").
    _heartbeat.start();

    // One-shot background fetch: a launch path that only knows a single
    // episode (Continue Watching, a search/quick-play deep link) carries no
    // episodeList — this fills it in so "episodio successivo" still shows up
    // a beat after playback starts instead of never.
    _resolveSeriesMetaIfMissing().whenComplete(() {
      if (mounted) _resolveEpisodeListIfMissing();
    });

    _armAutoHide();
    // On Android the ExoPlayer engine already pauses decoding natively when
    // backgrounded — this only gates the 15s heartbeat above (a wasted gRPC
    // round-trip while the app can't be seen), same as desktop/web.
    AppLifecycleReactor.instance.state.addListener(_onLifecycle);
  }

  void _onLifecycle() {
    if (!mounted) return;
    _heartbeat.setBackgrounded(AppLifecycleReactor.instance.isBackgrounded);
  }

  // See _transitioningEpisode's doc — the one guard every heartbeat/
  // dispose/backgrounding save site below goes through, instead of each
  // repeating the check.
  void _saveProgressGuarded() {
    if (_transitioningEpisode) return;
    _progress.save(_engine);
  }

  void _ensureEngineInitialized() {
    if (_engineInitialized) return;
    _engineInitialized = true;
    _engine.initialize(
      PlayerSubtitleStyle(
        fontSize: _settings.getSubtitleFontSize(),
        color: _settings.getSubtitleColor(),
        backgroundEnabled: _settings.getSubtitleBgEnabled(),
        bottomPadding: _settings.getSubtitleBottomPadding(),
      ),
      isLive: widget.args.isLive,
      bufferSeconds: _bufSec,
    );
    // The `??=` in build() cached the SizedBox.shrink() placeholder from
    // every build before this ran — drop it and force a rebuild so the next
    // build picks up the real buildView() now that the engine actually has
    // a controller. Without this the platform view would never mount:
    // nothing else is guaranteed to clear the cached placeholder promptly.
    if (mounted) setState(() => _videoView = null);
  }

  @override
  void dispose() {
    _stillWatching.detach();
    Pip.setEligible(false);
    Pip.active.removeListener(_onPipActive);
    if (Pip.onAction == _onPipAction) Pip.onAction = null;
    // Restore portrait + chrome FIRST — if the engine teardown below throws
    // (platform-view races on some devices) the screen must still not leave
    // the whole app stuck landscape / fullscreen.
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    AppLifecycleReactor.instance.state.removeListener(_onLifecycle);
    _hideTimer?.cancel();
    _errorGrace.cancel();
    _autoRetry.cancel();
    _resumeCoverSafetyTimer?.cancel();
    _posSub?.cancel();
    _stallWatchdog?.disarm();
    _optimisticSeekClearTimer?.cancel();
    _seekBarFocusNode.dispose();
    // Final save while the engine is still alive — catches everything since
    // the last heartbeat (e.g. the user backs out 8s after the last tick).
    _heartbeat.close();
    _progress.close(); // per-content "Formato", see content_view_mode.dart
    // Drop the prefetch still in flight: its getStreams → resolveStream →
    // getDetails chain runs up to ~50s and would keep resolving for a player
    // that is about to release this device's lease.
    _prefetcher.clear();
    // Best-effort, never blocks teardown — see ReleasePlaybackRequest's own
    // doc (contract "One device playing per profile"): frees this device's
    // hold on the lease at once instead of leaving it to lapse by itself
    // ~90s later, so switching to another device never has to wait. Not
    // called on an episode switch (playback stays on this same device).
    getIt<MediaRepository>().releasePlayback();
    WakelockPlus.disable();
    try {
      _engine.removeListener(_onEngine);
      _engine.dispose();
    } catch (_) {}
    getIt<PluginBloc>().resumePolling();
    super.dispose();
  }

  void _onEngine() {
    if (!mounted) return;
    final playing = _engine.playing;
    var needsRebuild = false;
    // Waiting for data is still playing: with the source gone the engine
    // spends several seconds there before it gives up.
    final active = playing || _engine.buffering;
    if (_wasPlaying && !active) _stoppedAt = DateTime.now();
    _wasPlaying = active;

    // Leaving the app while a video plays keeps it in a PiP window; a
    // video paused from the window's own button stays in it.
    _syncPip();

    // Wakelock is a platform-channel call — flip it only on an actual
    // play/pause change, not on every 4 Hz engine tick.
    if (playing != _wakelockOn) {
      _wakelockOn = playing;
      playing ? WakelockPlus.enable() : WakelockPlus.disable();
    }

    if (playing) {
      if (_playbackError != null) {
        _errorGrace.cancel();
        _playbackError = null;
        needsRebuild = true;
      }
      _progress.maybeApplyAudioPref(_engine);
    }

    // Not the last ticks of the version being left: already past the target,
    // they passed for the resume landed, and the new one opened from 0.
    if (_opened && !_transitioningEpisode) _progress.maybeResumeSeek(_engine);

    // Gated on the resume seek being done too (confirmed landed, or never
    // applicable), not just "playing/position arrived" — otherwise the
    // loading cover could lift on a tick that's still ~0 while the resume
    // seek above is in flight, flashing frame 0 right before it jumps
    // forward. _resumeCoverSafetyTimer is the backstop if the resume seek
    // itself never lands.
    if (!_started &&
        (playing || _engine.position > Duration.zero) &&
        _progress.isResumeDone) {
      _resumeCoverSafetyTimer?.cancel();
      Metrics.playFirstFrame();
      SourceMemory.remember(
          widget.args.epPluginId, widget.args.parentId, _curSourceLabel);
      _startedOnce = true;
      _started = true;
      needsRebuild = true;
    }

    // Guarded like the heartbeat above: mid-transition the engine can still
    // report the outgoing episode's high position against a _progress
    // already reassigned to the incoming one, which would immediately roll
    // it forward again and skip an episode in Continue Watching — the same
    // failure mode as the web player's equivalent bug.
    if (playing && !_transitioningEpisode) {
      _progress.maybeClear(_engine, prefetched: _prefetcher.cached);
    }

    if (playing != _lastPlaying) {
      _lastPlaying = playing;
      needsRebuild = true;
    }
    final buffering = _engine.buffering;
    if (buffering != _lastBuffering) {
      _lastBuffering = buffering;
      needsRebuild = true;
    }
    // Only real state changes rebuild the screen. The seek bar tracks the
    // position on its own via engine.positionStream (see _controls()), so a
    // 4 Hz position tick no longer rebuilds the transport UI.
    if (needsRebuild) setState(() {});
  }

  // Engine reported a playback error (bad URL, codec, repeated segment
  // failures). Many are transient and recover — hold for a grace window
  // before surfacing a blocking overlay.
  void _onEngineError(String msg) {
    // See profile_lease_conflict.dart: a lease held by another device
    // surfaces here as generic proxy-409 error text. Unlike a transient
    // decode/network error, this never self-recovers on its own (the lease
    // stays elsewhere until someone explicitly takes it back), so it skips
    // the grace window entirely and goes straight to the take-over prompt —
    // no "Riprova", no watchdog, ever, for this one.
    if (looksLikeProfileLeaseConflict(msg)) {
      _onPlaybackTakenOver('');
      return;
    }
    perf('mobile: engine error: $msg');
    // The engine drops "playing" together with the error, before or after
    // telling us: what counts is the state it was in until then. A stop older
    // than that is the user's pause.
    final stopped = _stoppedAt;
    if (_wasPlaying ||
        (stopped != null &&
            DateTime.now().difference(stopped) < const Duration(seconds: 3))) {
      _interrupted = _lastPos > Duration.zero && !looksLikeDecoderError(msg);
    }
    _errorGrace.cancel();
    _errorGrace.arm(() {
      if (mounted && !_engine.playing) {
        if (_tryLiveFailover()) return;
        _scheduleAutoRetry();
        setState(() => _playbackError = msg);
      }
    });
  }

  void _scheduleAutoRetry() {
    if (!_interrupted || _takeoverPrompt != null) return;
    _autoRetry.schedule(_runAutoRetry, at: _lastPos);
  }

  void _runAutoRetry() {
    if (!mounted || _takeoverPrompt != null) return;
    // Recovered, or moved on to something else, in the meantime.
    if (_playbackError == null &&
        context.read<PlaybackBloc>().state is! PlaybackFailed) {
      return;
    }
    // Nothing starts playing behind another app.
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null &&
        life != AppLifecycleState.resumed &&
        !Pip.active.value) {
      _autoRetry.postpone(_runAutoRetry);
      return;
    }
    _reopenCurrent();
  }

  // Contract "One device playing per profile": another device took over.
  // Learned either via a 409 from the proxy (_onEngineError above) or via
  // playback_elsewhere on this device's own next UpdateProgress
  // (PlaybackProgress.onPlaybackElsewhere, every 15s heartbeat). No
  // automatic retry/watchdog/take-back, ever — only the user's own explicit
  // "Riprendi qui" gets playback back on this device.
  void _onPlaybackTakenOver(String playingOn) {
    if (!mounted || _takeoverPrompt != null) return;
    _errorGrace.cancel();
    final resumePos = _engine.position;
    _engine.pause();
    // Best-effort — records exactly where this device stopped (mainly
    // matters for the 409 path, which never got to save anything; the
    // playback_elsewhere path already saved this same position as part of
    // the very heartbeat that revealed it).
    _saveProgressGuarded();
    setState(() {
      _playbackError = null;
      _takeoverPrompt = _TakeoverPrompt(
        message: playingOn.isNotEmpty
            ? 'Riproduzione spostata su «$playingOn».'
            : 'Questo profilo è ora in riproduzione su un altro dispositivo.',
        actionLabel: 'Riprendi qui',
        backLabel: 'Esci',
        onAction: () {
          setState(() => _takeoverPrompt = null);
          _reopenCurrent(atSec: resumePos.inSeconds, takeOver: true);
        },
      );
    });
  }

  // Backstop for _onEngine's own resume-confirmation gate on _started: if
  // the resume seek/confirmation never lands (dropped seek, no more
  // position ticks), don't leave the loading cover up forever. Cancelled
  // early in _onEngine the moment _started actually flips on its own.
  void _armResumeCoverSafetyTimer() {
    _resumeCoverSafetyTimer?.cancel();
    _resumeCoverSafetyTimer = Timer(kResumeCoverSafetyTimeout, () {
      if (mounted && !_started) setState(() => _started = true);
    });
  }

  Future<void> _onReady(PlaybackReady s) async {
    if (_opened) return;
    _opened = true;
    // The source actually resolved (empty for a direct URL) — becomes the
    // Continue Watching id from here on, see _curStreamId.
    if (s.streamId.isNotEmpty) {
      _curStreamId = s.streamId;
      _progress.mediaId = s.streamId;
    }
    if (s.sourceLabel.isNotEmpty) {
      _curSourceLabel = s.sourceLabel;
      _progress.args = _currentArgs(seekTo: _progress.args.seekTo);
    }
    _ensureEngineInitialized();
    _skipIntervals = parseSkipTimes(s.extra['skip_times']);
    _activeSkip = null;
    _skipDismissed = false;
    _skipLeft = null;
    _progress.onStreamOpened();
    _armResumeCoverSafetyTimer();
    await _engine.open(s.resolvedUrl,
        headers: s.httpHeaders,
        startPosition: _progress.pendingStartPosition,
        format:
            widget.args.isAudio ? s.format.forAudio(s.resolvedUrl) : s.format);
    _progress.markStarted(_engine);
    // The cold path's counterpart to the warm path's own clear in
    // _resolveEpisodeAt — this is the "new stream confirmed open" signal
    // for whichever path actually ran.
    _transitioningEpisode = false;
  }

  void _retry() {
    _autoRetry.reset();
    _reopenCurrent();
  }

  // Picture frozen while audio goes on, after the native surface re-attach
  // already failed (see PlayerEngine.onVideoFrozen). No restart-in-place
  // here like on TV: re-resolving gives the decoder a new source, which is
  // the strongest reset this screen has. Same budget as TV.
  final List<DateTime> _autoRestarts = [];

  void _onVideoFrozen() {
    // Same gates as the stall watchdog's isHealthy.
    if (!mounted ||
        !_opened ||
        !_started ||
        _transitioningEpisode ||
        _resolvingEpisode ||
        _takeoverPrompt != null ||
        _playbackError != null) {
      return;
    }
    final now = DateTime.now();
    _autoRestarts
        .removeWhere((t) => now.difference(t) > kVideoFrozenRestartWindow);
    if (_autoRestarts.length >= kVideoFrozenRestartBudget) {
      perf('mobile: video frozen — auto-reopen budget used up');
      return;
    }
    _autoRestarts.add(now);
    perf('mobile: video frozen — reopening (#${_autoRestarts.length})');
    _reopenCurrent();
  }

  /// Re-resolves and reopens what is playing now — "Riprova", the stall
  /// watchdog's second tier, and "Riprendi qui" after a take-over all land
  /// here, mirroring the TV player's own onRetry:
  ///
  ///  - resumes at [atSec] if given, else where playback actually got to
  ///    ([_lastPos]), and only falls back to the launch resume point when
  ///    nothing has ticked yet for this stream;
  ///  - re-resolves the *same source* ([_curStreamId], so the same language)
  ///    instead of re-running GetStreams and taking whatever comes first;
  ///  - builds a fresh [PlaybackProgress] so its resume seek is re-armed (the
  ///    old one is long confirmed, which made the reopen start at 0).
  void _reopenCurrent({int? atSec, bool takeOver = false}) {
    _errorGrace.cancel();
    _autoRetry.cancel();
    final bloc = context.read<PlaybackBloc>();
    final isLive = widget.args.isLive;
    // A direct URL (offline download) only applies to the title the screen
    // was opened with — after an episode switch, re-resolve that episode.
    final sameTitle = _curMediaId == widget.mediaId;
    final retrySec = isLive
        ? 0
        : (atSec ??
            (_lastPos > Duration.zero
                ? _lastPos.inSeconds
                : (sameTitle ? widget.args.seekTo : 0)));
    _progress = PlaybackProgress(
        replacing: _progress,
        args: _currentArgs(seekTo: retrySec),
        mediaId: _curStreamId ?? _curMediaId,
        onPlaybackElsewhere: _onPlaybackTakenOver);
    setState(() {
      _playbackError = null;
      _opened = false;
      _started = false;
    });
    // No _armResumeCoverSafetyTimer() here: _onReady arms it once the new
    // stream actually opens. Armed now, a resolve slower than its 5s would
    // lift the cover before the resume seek, flashing frame 0.
    _resumeCoverSafetyTimer?.cancel();
    final startPositionSec =
        resolveStartPositionSec(isLive: isLive, seekTo: retrySec);
    final directUrl = sameTitle ? widget.args.directUrl : null;
    final stream = _curStreamId;
    if (directUrl != null && directUrl.isNotEmpty) {
      bloc.add(UseDirectUrlEvent(
          url: directUrl,
          httpHeaders: widget.args.directUrlHeaders,
          format: widget.args.directUrlFormat));
    } else if (stream != null && stream.isNotEmpty) {
      bloc.add(SelectStreamEvent(
          pluginId: widget.args.epPluginId,
          streamId: stream,
          startPositionSec: startPositionSec,
          takeOver: takeOver));
    } else {
      bloc.add(InitializeVideoEvent(
        pluginId: widget.args.epPluginId,
        mediaId: _curMediaId,
        preferredLabel: _curSourceLabel,
        startPositionSec: startPositionSec,
        takeOver: takeOver,
      ));
    }
  }

  // ── Info panel ((i) button): what is playing, the video going on beside.
  PlayerInfo? _info;
  Future<PlayerInfo>? _infoDetails;

  void _openInfo() {
    final args = _currentArgs();
    final base = playerInfoFromArgs(args);
    final idx = _curEpisodeIndex;
    final live = widget.args.isLive && widget.args.liveMediaId.isNotEmpty;
    setState(() {
      _controlsVisible = false;
      _info = base;
      _infoDetails = loadPlayerInfo(getIt<MediaRepository>(), base,
          pluginId: live && widget.args.livePluginId.isNotEmpty
              ? widget.args.livePluginId
              : widget.args.epPluginId,
          itemId: live
              ? widget.args.liveMediaId
              : (idx >= 0 && idx < _curEpisodeList.length)
                  ? _curEpisodeList[idx]
                  : _curMediaId,
          seriesId: widget.args.parentId);
    });
  }

  void _closeInfo() => setState(() => _info = null);

  /// The PiP window's buttons (see Pip.onAction).
  void _onPipAction(String action) {
    if (!mounted) return;
    // Only what this stream's window can offer (see Pip.actions): a live one
    // carries the mute button alone, so a stray −10 s / pause / +10 s press
    // is ignored, exactly as the fullscreen controls hide them.
    if (!Pip.actions(live: widget.args.isLive).contains(action)) return;
    switch (action) {
      case 'mute':
        _togglePipMute();
      case 'rewind':
        _seekBy(-10);
      case 'forward':
        _seekBy(10);
      case 'toggle':
        _playOrPause();
    }
  }

  /// The window's mute button: silences the stream keeping the level it was
  /// at (a fixed 100 would override a volume the user already lowered), and
  /// puts that level back on the second press. The window is pushed right
  /// after so its icon follows the press.
  void _togglePipMute() {
    if (_pipMutedVolume == null) {
      _pipMutedVolume = _engine.volume > 0 ? _engine.volume : _engine.maxVolume;
      _engine.setVolume(0);
    } else {
      final restore = _pipMutedVolume!;
      _pipMutedVolume = null;
      _engine.setVolume(restore);
    }
    _syncPip();
  }

  /// Back to the full screen with the audio off: put it back, this screen has
  /// no button to do it (grep: no volume control here at all).
  void _onPipActive() {
    if (!mounted || Pip.active.value || _pipMutedVolume == null) return;
    final restore = _pipMutedVolume!;
    _pipMutedVolume = null;
    _engine.setVolume(restore);
    _syncPip();
  }

  // The window's params, in step with the player: the buttons it may show
  // (live), its middle icon (playing) and its mute icon (muted).
  void _syncPip() {
    final size = _engine.videoSize;
    Pip.setEligible(
      (_engine.playing || Pip.active.value) && _started && !widget.args.isAudio,
      width: (size?.width ?? 16).round(),
      height: (size?.height ?? 9).round(),
      playing: _engine.playing,
      live: widget.args.isLive,
      muted: _pipMutedVolume != null,
    );
  }

  void _seekBy(int secs) {
    final d = _engine.duration;
    var t =
        (_optimisticSeekTarget ?? _engine.position) + Duration(seconds: secs);
    if (t < Duration.zero) t = Duration.zero;
    if (d > Duration.zero && t > d) t = d;
    _engine.seek(t);
    _optimisticSeekTarget = t;
    _optimisticSeekClearTimer?.cancel();
    _optimisticSeekClearTimer = Timer(const Duration(milliseconds: 1200), () {
      _optimisticSeekTarget = null;
    });
    _armAutoHide();
  }

  // ── Episode navigation ─────────────────────────────────────────────────────

  bool get _hasNextEpisode =>
      _curEpisodeIndex < _curEpisodeList.length - 1 ||
      (_curSeasonIndex < _curSeasonIds.length - 1 && _curSeasonIds.isNotEmpty);

  bool get _hasPreviousEpisode =>
      _curEpisodeIndex > 0 || (_curSeasonIndex > 0 && _curSeasonIds.isNotEmpty);

  // One-shot: backfill the series id / name / synopsis / genres when the
  // launch path didn't pass them — mirrors the TV player's
  // _resolveSeriesMetaIfMissing. Without a parent id the episode list below
  // can't be rebuilt either (no prev/next, no auto-advance) and the
  // Continue Watching row lands without its series overline/plot.
  Future<void> _resolveSeriesMetaIfMissing() async {
    final a = _baseArgs;
    if (a.isLive || a.isAudio) return;
    if (a.showTitle.isNotEmpty &&
        a.plot.isNotEmpty &&
        a.parentId.isNotEmpty &&
        a.genres.isNotEmpty) {
      return;
    }
    try {
      final repo = getIt<MediaRepository>();
      var parentId = a.parentId;
      var plot = '';
      var genres = const <String>[];
      var rating = 0.0;
      var year = 0;
      if (parentId.isEmpty) {
        // Episodes carry their series id (show_id); a standalone movie has
        // none and its own plot is the one to keep.
        final self = await repo.getDetails(a.epPluginId, _curMediaId);
        if (!mounted) return;
        parentId = self.item.showId;
        if (self.hasMovie()) {
          plot = self.movie.plot;
          genres = self.movie.genres;
          year = self.movie.year;
        }
        rating = self.item.rating;
        if (year == 0) year = self.item.year;
      }
      var showTitle = '';
      if (parentId.isNotEmpty) {
        final res = await repo.getDetails(a.epPluginId, parentId);
        if (!mounted) return;
        showTitle = res.item.title;
        if (rating <= 0) rating = res.item.rating;
        if (year == 0) year = res.item.year;
        if (res.hasSeries()) {
          if (plot.isEmpty) plot = res.series.plot;
          if (genres.isEmpty) genres = res.series.genres;
          if (year == 0) year = res.series.year;
        }
      }
      if (!mounted) return;
      setState(() {
        _baseArgs = _baseArgs.withSeriesMeta(
          parentId: parentId,
          showTitle: showTitle,
          plot: plot,
          genres: genres,
          rating: rating,
          year: year,
        );
      });
      _progress.args = _currentArgs(seekTo: _progress.args.seekTo);
    } catch (_) {
      // best-effort — the CW card falls back to the episode title / no plot
    }
  }

  // One-shot: rebuild the episode list when the launch path didn't pass one
  // — a Continue Watching tap carries only the single episode (parentId +
  // its own title), same gap the TV player already backfills for (see
  // playback_screen/view.dart's _resolveEpisodeListIfMissing). _curMediaId
  // here can be a resolved stream id rather than a bare episode id, so a
  // direct id match isn't guaranteed — falls back to title, then a loose
  // substring match.
  Future<void> _resolveEpisodeListIfMissing() async {
    if (widget.args.isLive ||
        _curEpisodeList.isNotEmpty ||
        _baseArgs.parentId.isEmpty) {
      return;
    }
    final target = episodeMatchKey(_curTitle);
    try {
      final eps = await resolvePlaybackEpisodes(getIt<MediaRepository>(),
          pluginId: widget.args.epPluginId,
          parentId: _baseArgs.parentId,
          target: target,
          seasonNumber: widget.args.seasonNumber,
          cancelled: () => !mounted);
      if (eps != null) {
        _applyResolvedEpisodes(eps, target);
        // After the list: the current season is read off the episode this
        // just landed on.
        await _resolveSeasonsIfMissing();
      }
    } catch (_) {
      // ignore — no next-episode nav this session
    }
  }

  // One-shot: the season list a crossing needs when the launch didn't carry
  // one (a Continue Watching resume knows only the episode and its parent —
  // see continue_watching_launch.dart), the same lookup the TV player does.
  // Without it the rebuilt list is the only thing the player knows and the
  // series stops dead at its last episode: no "Prossimo episodio", and a
  // crossing requested anyway (auto-advance, the next button) falls out of
  // stepToAdjacentSeason(allSeasonIds: []) as null.
  Future<void> _resolveSeasonsIfMissing() async {
    if (widget.args.isLive ||
        _curSeasonIds.isNotEmpty ||
        _baseArgs.parentId.isEmpty) {
      return;
    }
    try {
      final res = await getIt<MediaRepository>()
          .getDetails(widget.args.epPluginId, _baseArgs.parentId);
      final seasons = seasonsOfDetails(res,
          currentSeasonNumber:
              numberForEpisode(_curSeasonNumbers, _curEpisodeIndex));
      if (!mounted || seasons == null) return;
      setState(() {
        _curSeasonIds = seasons.ids;
        _curSeasonLabels = seasons.labels;
        _curSeasonIndex = seasons.seasonIndex;
      });
    } catch (_) {
      // ignore — no season crossing this session
    }
  }

  void _applyResolvedEpisodes(List<PlaybackEpisode> eps, String target) {
    if (!mounted) return;
    final idx =
        matchPlaybackEpisode(eps, currentId: _curMediaId, target: target);
    if (idx < 0) return;
    setState(() {
      _curEpisodeList = [for (final e in eps) e.id];
      _curEpisodeTitles = [for (final e in eps) e.title];
      _curEpisodeThumbs = [for (final e in eps) e.thumb];
      _curEpisodeNumbers = [for (final e in eps) e.episodeNumber];
      _curSeasonNumbers = [for (final e in eps) e.seasonNumber];
      _curEpisodeIndex = idx;
    });
    // Same stream, more context: _progress keeps its resume seek but must
    // see the episode list too — otherwise finishing this episode dropped
    // the whole series from Continue Watching (no "next" known) instead of
    // rolling it forward, and the S/E badge stayed blank.
    _progress.args = _currentArgs(seekTo: _progress.args.seekTo);
    _inferSourceLabelIfMissing(eps[idx].id);
    // The sheet was already open: "Lingua" can be asked for only now.
    if (_tracksSheet != null) {
      _loadLanguages().then((_) {
        if (mounted) _tracksSheet?.call(() {});
      });
    }
  }

  /// A Continue Watching launch carries the stream id but not its source
  /// label — without the label, the next episode resolved with whatever
  /// source came first (often another language). Recovered once from this
  /// episode's own sources; see source_continuity.dart.
  Future<void> _inferSourceLabelIfMissing(String episodeId) async {
    final stream = _curStreamId;
    if (_curSourceLabel.isNotEmpty || stream == null) return;
    final label = await inferSourceLabel(getIt<MediaRepository>(),
        pluginId: widget.args.epPluginId,
        episodeId: episodeId,
        streamId: stream);
    if (!mounted || label == null || _curSourceLabel.isNotEmpty) return;
    if (_curStreamId != stream) return; // moved on meanwhile
    _curSourceLabel = label;
    _progress.args = _currentArgs(seekTo: _progress.args.seekTo);
  }

  void _onPosition(Duration pos) {
    if (!mounted) return;
    _stallWatchdog?.recordProgress();
    _liveFailover?.playing();
    if (pos > Duration.zero && !_transitioningEpisode) _lastPos = pos;
    if (_interrupted && _engine.playing) {
      _autoRetry.progressed(pos);
      if (!_autoRetry.started) _interrupted = false;
    }
    if (widget.args.isLive) return;

    final active = activeSkipInterval(_skipIntervals, pos);
    final auto = _autoSkipRuns(pos)
        ? _autoplay.skip.tick(pos, active, _autoplay.skipIntroSec)
        : AutoSkipTick(left: active == null ? null : _skipLeft);
    if (auto.seekTo != null) {
      _engine.seek(auto.seekTo!);
      setState(() {
        _activeSkip = active;
        _skipDismissed = true;
        _skipLeft = null;
      });
    } else if (active != _activeSkip || auto.left != _skipLeft) {
      setState(() {
        if (active != null && active != _activeSkip) _skipDismissed = false;
        _activeSkip = active;
        _skipLeft = auto.left;
      });
    }

    final dur = _engine.duration;
    if (dur.inSeconds <= kMinDurationForEndOfEpisodeLogicSec) return;

    // Warm the next episode (stream + fresh metadata) once we're most of
    // the way through this one — same-season only, a season-boundary next
    // still resolves cold (rarer, and finding it needs its own browse()).
    _prefetcher.maybeStartInSeason(
      position: pos,
      duration: dur,
      episodeList: _curEpisodeList,
      episodeTitles: _curEpisodeTitles,
      episodeIndex: _curEpisodeIndex,
      currentSourceLabel: _curSourceLabel,
    );

    if (!_hasNextEpisode) return;
    var tick = nextEpisodeTick(
        position: pos,
        duration: dur,
        skips: _skipIntervals,
        dismissed: _nextEpisodeDismissed,
        nextSec: _autoplay.nextEpisodeSec);
    if (_autoplay.arrivedAtEnd(tick)) {
      // «Mai da solo»: the last picture stays, with the way to go on, back
      // if it had been closed.
      _nextEpisodeDismissed = false;
      _engine.pause();
      tick = const NextEpisodeTick(bannerSecs: kNextEpisodeNever);
    }
    if (_nextEpisodeSecs != tick.bannerSecs) {
      setState(() => _nextEpisodeSecs = tick.bannerSecs);
    }
    if (tick.advance && !_autoAdvanced && !_resolvingEpisode) {
      _autoAdvanced = true;
      if (_stillWatching.shouldAsk) {
        _askStillWatching();
      } else {
        _stillWatching.noteAutoAdvance();
        _goToNextEpisode();
      }
    }
  }

  // The count follows a video that is really playing where it should: not
  // before the resume point is reached, nor under a prompt.
  bool _autoSkipRuns(Duration pos) =>
      pos > Duration.zero &&
      _started &&
      _progress.isResumeDone &&
      !_transitioningEpisode &&
      !_resolvingEpisode &&
      _playbackError == null &&
      _takeoverPrompt == null &&
      _engine.playing &&
      !_engine.buffering;

  bool get _skipShown =>
      _activeSkip != null &&
      !_skipDismissed &&
      // The countdown banner already offers "Vai subito".
      !(_activeSkip!.type == SkipType.ed && _nextEpisodeSecs != null) &&
      // «Subito» is about to skip it: no button for a moment.
      !(_engine.playing &&
          _autoplay.skip.skipsAtOnce(_activeSkip!, _autoplay.skipIntroSec));

  /// Skipped or closed: nothing skips it by itself any more.
  void _dismissSkip() {
    final skip = _activeSkip;
    if (skip != null) _autoplay.skip.settle(skip);
    setState(() {
      _skipDismissed = true;
      _skipLeft = null;
    });
  }

  /// Back while the seconds are counted: only the count goes.
  bool _cancelAutoSkip() {
    final skip = _activeSkip;
    if (_skipLeft == null || skip == null || !_skipShown) return false;
    _autoplay.skip.settle(skip);
    setState(() => _skipLeft = null);
    return true;
  }

  void _playOrPause() {
    if (_engine.playing || !_playNextFromEnd()) _engine.playOrPause();
  }

  // Play on an episode held at its end («Mai da solo») goes on to the next
  // one: it would start over.
  bool _playNextFromEnd() {
    if (!_hasNextEpisode ||
        !_autoplay.heldAtEnd(_engine.position, _engine.duration)) {
      return false;
    }
    _goToNextEpisode();
    return true;
  }

  // "Stai ancora guardando?" (still_watching.dart): the countdown would
  // start the next episode by itself — pause and ask first. Reuses the
  // takeover overlay: same two buttons, same gates on the watchdogs.
  void _askStillWatching() {
    if (!mounted || _takeoverPrompt != null) return;
    _engine.pause();
    setState(() {
      _nextEpisodeSecs = null;
      _takeoverPrompt = _TakeoverPrompt(
        message: stillWatchingMessage(widget.args.showTitle),
        actionLabel: 'Continua',
        backLabel: 'Esci',
        icon: Icons.bedtime_rounded,
        onAction: () {
          setState(() => _takeoverPrompt = null);
          _goToNextEpisode();
        },
      );
    });
  }

  Future<void> _goToNextEpisode() async {
    if (_resolvingEpisode || !_hasNextEpisode) return;
    _errorGrace.cancel();
    setState(() {
      _resolvingEpisode = true;
      _nextEpisodeSecs = null;
    });
    try {
      await _resolveEpisodeAt(_curEpisodeIndex + 1, _curEpisodeList,
          _curEpisodeTitles, _curSeasonIndex);
    } catch (e) {
      if (mounted) {
        setState(() {
          _resolvingEpisode = false;
          _playbackError = 'Impossibile cambiare episodio: ${grpcMessage(e)}';
        });
      }
    }
  }

  Future<void> _goToPreviousEpisode() async {
    if (_resolvingEpisode || !_hasPreviousEpisode) return;
    _errorGrace.cancel();
    setState(() {
      _resolvingEpisode = true;
      _nextEpisodeSecs = null;
    });
    try {
      await _resolveEpisodeAt(_curEpisodeIndex - 1, _curEpisodeList,
          _curEpisodeTitles, _curSeasonIndex);
    } catch (e) {
      if (mounted) {
        setState(() {
          _resolvingEpisode = false;
          _playbackError = 'Impossibile cambiare episodio: ${grpcMessage(e)}';
        });
      }
    }
  }

  Future<void> _resolveEpisodeAt(
    int newIndex,
    List<String> episodeList,
    List<String> episodeTitles,
    int seasonIndex,
  ) async {
    final repo = getIt<MediaRepository>();

    if (newIndex < 0 || newIndex >= episodeList.length) {
      // Season boundary, either direction: newIndex < 0 steps back a season
      // (landing on its last episode), past the end steps forward one.
      final step = await stepToAdjacentSeason(
        repo,
        pluginId: widget.args.epPluginId,
        allSeasonIds: _curSeasonIds,
        seasonIndex: seasonIndex,
        forward: newIndex >= 0,
      );
      if (step == null) {
        // The adjacent season holds no episodes (specials, a directory the
        // plugin never filled), or there is no season past either end: the TV
        // player says so — say it here too, instead of a spinner that switches
        // off with nothing happening.
        if (mounted) {
          setState(() {
            _resolvingEpisode = false;
            _playbackError = newIndex >= 0
                ? 'Fine della serie: nessun episodio successivo'
                : 'Nessun episodio precedente';
          });
        }
        return;
      }
      final season = step.episodes;
      final newSeasonIndex = step.seasonIndex;
      final newIds = season.ids;
      final newTitles = season.titles;
      final newThumbs = season.thumbs;
      final newEpNums = season.episodeNumbers;
      final newSeasonNums = season.seasonNumbers;
      // What the commit below replaces. The recursion's cold path awaits
      // getStreams (20s timeout) and can throw on any RPC error, and its
      // callers only clear _resolvingEpisode and show a message — so without
      // putting it back, _curEpisodeIndex (still the episode playing, in the
      // OLD list) ends up indexing the ADJACENT season's list for the rest of
      // the session: "next" reads as gone, "previous" stays up but every tap
      // steps forward from the last season and returns null with no message,
      // and neither list is ever backfilled again (both are one-shot).
      final prevList = _curEpisodeList;
      final prevTitles = _curEpisodeTitles;
      final prevThumbs = _curEpisodeThumbs;
      final prevEpNums = _curEpisodeNumbers;
      final prevSeasonNums = _curSeasonNumbers;
      final prevSeasonIndex = _curSeasonIndex;
      if (mounted) {
        setState(() {
          _curEpisodeList = newIds;
          _curEpisodeTitles = newTitles;
          _curEpisodeThumbs = newThumbs;
          _curEpisodeNumbers = newEpNums;
          _curSeasonNumbers = newSeasonNums;
          _curSeasonIndex = newSeasonIndex;
        });
      }
      final targetIndex = step.episodeIndex;
      try {
        await _resolveEpisodeAt(targetIndex, newIds, newTitles, newSeasonIndex);
      } catch (_) {
        if (mounted) {
          setState(() {
            _curEpisodeList = prevList;
            _curEpisodeTitles = prevTitles;
            _curEpisodeThumbs = prevThumbs;
            _curEpisodeNumbers = prevEpNums;
            _curSeasonNumbers = prevSeasonNums;
            _curSeasonIndex = prevSeasonIndex;
          });
        }
        rethrow;
      }
      return;
    }

    final newMediaId = episodeList[newIndex];
    final newTitle =
        newIndex < episodeTitles.length ? episodeTitles[newIndex] : null;

    // Warm path: this exact episode was already resolved in the background
    // near the end of the previous one (see episode_prefetch.dart) — skip
    // getStreams/resolveStream entirely and open the cached URL directly,
    // bypassing PlaybackBloc so there's no ResolvingMediaStream spinner
    // flash in between.
    final prefetched = _prefetcher.cached;
    if (prefetched != null && prefetched.mediaId == newMediaId) {
      final url = prefetched.resolvedUrl;
      final headers = prefetched.httpHeaders;
      final sourceLabel = prefetched.sourceLabel;
      final title = prefetched.title;
      final rating = prefetched.rating;
      final durationSeconds = prefetched.durationSeconds;
      final year = prefetched.year;
      final skipTimes = prefetched.skipTimesJson;
      final streamId = prefetched.streamId;
      _prefetcher.clear();
      // Final save for the outgoing episode, using the engine's position
      // exactly as it still is right now — must run before stop() (which
      // zeroes it) and before _progress gets reassigned below. See
      // _transitioningEpisode's doc: set right after, not any earlier, so
      // the normal heartbeat keeps covering the outgoing episode for as long
      // as it's genuinely still playing (this warm path is fast, but the
      // cold path below can spend up to ~20s resolving before it gets here).
      _saveProgressGuarded();
      _transitioningEpisode = true;
      _engine.stop();
      _lastPos = Duration.zero;
      _curStreamId = streamId;
      setState(() {
        _curEpisodeIndex = newIndex;
        _curMediaId = newMediaId;
        _curSourceLabel = sourceLabel;
        _curTitle = title ?? newTitle ?? _curTitle;
        _curRating = rating;
        _curDurationSeconds = durationSeconds;
        _curYear = year;
        // This path bypasses PlaybackReady entirely (see the comment above),
        // which is the only other place these get set — without this, skip
        // markers would either keep showing the previous episode's markers
        // or (worse) silently do nothing for every prefetched transition.
        _skipIntervals = parseSkipTimes(skipTimes);
        _activeSkip = null;
        _skipDismissed = false;
        _skipLeft = null;
        _autoplay.newEpisode();
        _opened = true;
        _started = false;
        _resolvingEpisode = false;
        _autoAdvanced = false;
        _nextEpisodeDismissed = false;
        _playbackError = null;
      });
      _progress = PlaybackProgress(
          replacing: _progress,
          args: _currentArgs(),
          mediaId: streamId,
          onPlaybackElsewhere: _onPlaybackTakenOver);
      _progress.onStreamOpened();
      _armResumeCoverSafetyTimer();
      await _engine.open(url,
          headers: headers, startPosition: _progress.pendingStartPosition);
      if (mounted) _progress.markStarted(_engine);
      _transitioningEpisode = false;
      return;
    }
    _prefetcher.clear();

    // Cold path: fetch the stream sources and this episode's own rating/
    // duration/year in parallel — those still come from GetDetails (poster
    // is now episodeThumbs[index]/seriesPoster, see episode_poster.dart;
    // plot is always the series' own, see PlaybackArgs.copyWith).
    //
    // Both timed: `.timeout()` on streamsFuture surfaces as a thrown
    // TimeoutException, caught by the try/catch around this whole call in
    // _goToNextEpisode/_goToPreviousEpisode (clears _resolvingEpisode, shows
    // an error) — without it, a hang here (not a thrown error, the RPC just
    // never returning) left the spinner on those buttons forever, nothing
    // in the call chain able to time it out on its own. urgent: true on
    // getDetails for the same reason as episode_popup.dart: a live Android
    // TV trace showed the non-urgent dedup/cache path stall
    // for 15-30+s past when the RPC itself had already answered — this is
    // the same "user is actively waiting" shape that fix targeted.
    final streamsFuture = repo
        .getStreams(widget.args.epPluginId, newMediaId)
        .timeout(const Duration(seconds: 20));
    DetailsResponse? details;
    try {
      details = await repo
          .getDetails(widget.args.epPluginId, newMediaId, urgent: true)
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // metadata is a nice-to-have — a stream that still resolves is what
      // actually matters here. Already catches a timeout too.
    }
    final streamsRes = await streamsFuture;
    final sources = streamsRes.sources;

    // Prefer the same source label already playing; fall back to the first
    // source rather than bouncing out to an episode picker mid-binge.
    final match = pickSourceByLabel(sources, _curSourceLabel);

    if (!mounted) return;

    if (match != null) {
      final ep =
          (details != null && details.hasEpisode()) ? details.episode : null;
      // Same reasoning as the warm path above — final save + set the flag
      // right before stop(), not any earlier (the getStreams/getDetails
      // fetches just above can take up to ~20s, during which the outgoing
      // episode is still genuinely playing and should keep being
      // heartbeat-saved normally).
      _saveProgressGuarded();
      _transitioningEpisode = true;
      _engine.stop();
      _lastPos = Duration.zero;
      _curStreamId = match.id;
      setState(() {
        _curEpisodeIndex = newIndex;
        _curMediaId = newMediaId;
        _curSourceLabel = match.label;
        _curTitle = (details != null && details.item.title.isNotEmpty)
            ? details.item.title
            : (newTitle ?? _curTitle);
        _curRating = (ep != null && ep.vote > 0) ? ep.vote : null;
        _curDurationSeconds =
            (ep != null && ep.duration > 0) ? ep.duration * 60 : null;
        _curYear = (details != null && details.item.year > 0)
            ? details.item.year
            : null;
        // The upcoming PlaybackReady's own _onReady handler repopulates
        // these from that episode's own extra['skip_times'] — reset now so
        // the previous episode's markers can't briefly linger/mismatch.
        _skipIntervals = const [];
        _activeSkip = null;
        _skipDismissed = false;
        _skipLeft = null;
        _autoplay.newEpisode();
        _opened = false;
        _started = false;
        _resolvingEpisode = false;
        _autoAdvanced = false;
        _nextEpisodeDismissed = false;
        _playbackError = null;
      });
      _progress = PlaybackProgress(
          replacing: _progress,
          args: _currentArgs(),
          mediaId: match.id,
          onPlaybackElsewhere: _onPlaybackTakenOver);
      context.read<PlaybackBloc>().add(
            SelectStreamEvent(
                pluginId: widget.args.epPluginId, streamId: match.id),
          );
    } else {
      setState(() => _resolvingEpisode = false);
      _engine.stop();
      context.pushReplacement(
        '/episode/${widget.args.epPluginId}/${Uri.encodeComponent(newMediaId)}',
        extra: {
          'episodeList': episodeList,
          'episodeTitles': episodeTitles,
          'episodeThumbs': _curEpisodeThumbs,
          'episodeNumbers': _curEpisodeNumbers,
          'seasonNumbers': _curSeasonNumbers,
          'episodeIndex': newIndex,
          'allSeasonIds': _curSeasonIds,
          'allSeasonLabels': _curSeasonLabels,
          'seasonIndex': _curSeasonIndex,
          'sourceLabel': _curSourceLabel,
          'showTitle': _baseArgs.showTitle,
          'parentId': _baseArgs.parentId,
        },
      );
    }
  }

  /// [widget.args] rebuilt around the episode currently playing — so
  /// [_progress]'s continue-watching / remembered-audio-language logic
  /// (which reads `args.episodeIndex`/`episodeList`/`mediaId`) stays correct
  /// after switching episodes in place. `plot` has no override here at all
  /// (see PlaybackArgs.copyWith) — Continue Watching always shows the
  /// series' own synopsis.
  ///
  /// [seekTo] defaults to 0 (a new episode always starts from the top); the
  /// one exception is _onPlaybackTakenOver's "Riprendi qui", which passes
  /// the position playback stopped at — same episode, so [_progress] must
  /// still resume-seek there instead of opening at 0.
  PlaybackArgs _currentArgs({int seekTo = 0}) => _baseArgs.copyWith(
        title: _curTitle,
        episodeList: _curEpisodeList,
        episodeTitles: _curEpisodeTitles,
        episodeThumbs: _curEpisodeThumbs,
        episodeNumbers: _curEpisodeNumbers,
        seasonNumbers: _curSeasonNumbers,
        episodeIndex: _curEpisodeIndex,
        sourceLabel: _curSourceLabel,
        seasonIndex: _curSeasonIndex,
        seekTo: seekTo,
        poster: posterForEpisode(
          episodeThumbs: _curEpisodeThumbs,
          index: _curEpisodeIndex,
          seriesCoverUrl: widget.args.seriesCoverUrl,
          seriesPoster: widget.args.seriesPoster,
          fallback: widget.args.poster,
        ),
        rating: _curRating,
        durationSeconds: _curDurationSeconds,
        year: _curYear,
      );

  void _armAutoHide() {
    // The tracks sheet re-arms this from a `.whenComplete` once its Future
    // settles (see _showTracksSheet): the player route can be torn down
    // while the sheet is still open, and arming then would leave a Timer
    // nothing ever cancels — dispose() already ran.
    if (!mounted) return;
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _armAutoHide();
  }

  // Back pressed twice in a row (top-left arrow, loading/error overlays)
  // used to pop the player AND the page underneath it.
  bool _exiting = false;

  void _exit() {
    if (_exiting) return;
    _exiting = true;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/home');
    }
  }

  @override
  Widget build(BuildContext context) {
    // System Back closes the info panel first.
    return PopScope(
      canPop: _info == null && !(_skipLeft != null && _skipShown),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _info != null ? _closeInfo() : _cancelAutoSkip();
      },
      child: _scaffold(context),
    );
  }

  Widget _scaffold(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: BlocListener<PlaybackBloc, PlaybackState>(
        listener: (context, s) {
          if (s is PlaybackReady) _onReady(s);
          // A resolve failure after _resolveEpisodeAt's cold path already
          // set _transitioningEpisode (stream resolution errored out before
          // ever reaching PlaybackReady/_onReady, which is otherwise the
          // only place that clears it) must not leave the heartbeat/dispose
          // save disabled for the rest of the session.
          if (s is PlaybackFailed) {
            _transitioningEpisode = false;
            // Another attempt planned: the overlay says so.
            if (!_tryLiveFailover()) setState(_scheduleAutoRetry);
          }
          if (s is PlaybackPlayingElsewhere) {
            _transitioningEpisode = false;
            setState(() {
              _takeoverPrompt = _TakeoverPrompt(
                message: s.message,
                actionLabel: 'Guarda qui',
                backLabel: 'Annulla',
                onAction: () {
                  setState(() => _takeoverPrompt = null);
                  context.read<PlaybackBloc>().add(SelectStreamEvent(
                        pluginId: s.pluginId,
                        streamId: s.streamId,
                        startPositionSec: s.startPositionSec,
                        takeOver: true,
                      ));
                },
              );
            });
          }
        },
        child: GestureDetector(
          onTap: () => _info != null ? _closeInfo() : _toggleControls(),
          behavior: HitTestBehavior.opaque,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: Center(
                  // Audio-only media (mediaType "music"): artwork instead of
                  // a black video surface — same as the TV player. The
                  // engine still decodes the audio either way.
                  child: widget.args.isAudio
                      ? PlayerAudioArtwork(
                          poster: widget.args.poster,
                          title: _curTitle,
                          artist: widget.args.artist)
                      : (_videoView ??= _engine.buildView()),
                ),
              ),
              // Picture-in-picture shows the video alone: everything else
              // stays mounted (state, focus, timers) but is not drawn.
              ValueListenableBuilder<bool>(
                valueListenable: Pip.active,
                builder: (context, inPip, layers) =>
                    Offstage(offstage: inPip, child: layers),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    BlocBuilder<PlaybackBloc, PlaybackState>(
                      builder: (context, s) {
                        final Widget child;
                        if (_takeoverPrompt != null) {
                          child = KeyedSubtree(
                            key: const ValueKey('takeover'),
                            child: _TakeoverOverlay(
                                prompt: _takeoverPrompt!, onBack: _exit),
                          );
                        } else if (_playbackError != null) {
                          child = KeyedSubtree(
                            key: const ValueKey('error'),
                            child: _ErrorOverlay(
                              message: _playbackError!,
                              retrying: _autoRetry.pending,
                              onBack: _exit,
                              onRetry: _retry,
                            ),
                          );
                        } else if (s is PlaybackFailed) {
                          child = KeyedSubtree(
                            key: const ValueKey('error'),
                            child: _ErrorOverlay(
                              message: s.errorMessage,
                              retrying: _autoRetry.pending,
                              onBack: _exit,
                              onRetry: _retry,
                            ),
                          );
                        } else if (s is! PlaybackReady || !_started) {
                          // Loading: only the spinner (dead-centre) + a back
                          // button — no transport controls competing for the
                          // centre of the screen. Stays up through the open()/
                          // first-decode gap (which now also covers the resume
                          // seek landing, not just the first decoded frame — see
                          // _onEngine's own _started gate).
                          child = KeyedSubtree(
                            key: const ValueKey('loading'),
                            child: _LoadingOverlay(
                              state: s,
                              onBack: _exit,
                              background: PlayerLoadingBackdrop(
                                imageUrl: posterForEpisode(
                                  episodeThumbs: _curEpisodeThumbs,
                                  index: _curEpisodeIndex,
                                  seriesCoverUrl: widget.args.seriesCoverUrl,
                                  seriesPoster: widget.args.seriesPoster,
                                  fallback: widget.args.poster,
                                ),
                                title: _curTitle ?? '',
                                subtitle: widget.args.subtitle,
                                resumeAtSeconds:
                                    widget.args.isLive || _startedOnce
                                        ? 0
                                        : widget.args.seekTo,
                                notice: _startedOnce
                                    ? ''
                                    : widget.args.languageNotice,
                              ),
                            ),
                          );
                        } else {
                          // One key ('ready') for both sub-states below — toggling
                          // _controlsVisible must stay the instant show/hide it
                          // always was, not get pulled into the cover-reveal
                          // crossfade this AnimatedSwitcher exists for.
                          child = KeyedSubtree(
                            key: const ValueKey('ready'),
                            child: _controlsVisible
                                ? _controls()
                                : const SizedBox.shrink(),
                          );
                        }
                        // One crossfade for the whole cover→ready transition
                        // (loading/error → controls) — see kResumeCoverSafetyTimeout
                        // and _onEngine's _started gate for what "ready" waits on.
                        return Positioned.fill(
                          child: AnimatedSwitcher(
                            duration: motionDuration(
                                const Duration(milliseconds: 400)),
                            child: child,
                          ),
                        );
                      },
                    ),
                    // Mid-playback rebuffer cue. The loading overlay above only
                    // covers the initial resolve/first frame; after that a stall
                    // used to look exactly like a frozen video (the TV overlay
                    // shows its spinner in this case too).
                    if (_started &&
                        _lastBuffering &&
                        _playbackError == null &&
                        _takeoverPrompt == null)
                      const IgnorePointer(
                        child: Center(
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: CircularProgressIndicator(
                                strokeWidth: 3, color: Colors.white),
                          ),
                        ),
                      ),
                    if (_skipShown)
                      Positioned(
                        right: 16,
                        bottom: 84,
                        child: SafeArea(
                          child: Builder(builder: (_) {
                            final outroToNext =
                                _activeSkip!.type == SkipType.ed &&
                                    _hasNextEpisode &&
                                    !_resolvingEpisode;
                            return PointerSkipButton(
                              label: outroToNext
                                  ? 'Prossimo episodio'
                                  : skipLabel(_activeSkip!, _skipLeft),
                              icon: outroToNext
                                  ? Icons.skip_next_rounded
                                  : Icons.fast_forward_rounded,
                              onSkip: () {
                                if (outroToNext) {
                                  _dismissSkip();
                                  _autoAdvanced = true;
                                  _goToNextEpisode();
                                } else {
                                  _engine.seek(Duration(
                                      milliseconds:
                                          (_activeSkip!.end * 1000).toInt()));
                                  _dismissSkip();
                                }
                              },
                              onDismiss: _dismissSkip,
                            );
                          }),
                        ),
                      ),
                    if (_nextEpisodeSecs != null)
                      Positioned(
                        right: 16,
                        bottom: 16,
                        child: SafeArea(
                          // Same card as desktop/web (and TV's): next title,
                          // "Vai subito", close.
                          child: PointerNextEpisodeBanner(
                            secsRemaining: _nextEpisodeSecs!,
                            nextTitle:
                                _curEpisodeIndex + 1 < _curEpisodeTitles.length
                                    ? _curEpisodeTitles[_curEpisodeIndex + 1]
                                    : null,
                            nextKind:
                                _curEpisodeIndex + 1 < _curEpisodeList.length
                                    ? episodeKindOf(widget.args.epPluginId,
                                        _curEpisodeList[_curEpisodeIndex + 1])
                                    : '',
                            onPlay: () {
                              _autoAdvanced = true;
                              _goToNextEpisode();
                            },
                            onDismiss: () => setState(() {
                              _nextEpisodeDismissed = true;
                              _nextEpisodeSecs = null;
                              _skipDismissed = true;
                            }),
                          ),
                        ),
                      ),
                    if (_info != null)
                      // Taps inside the panel stay there (scroll, close),
                      // not the screen's show/hide.
                      GestureDetector(
                        onTap: () {},
                        child: PlayerInfoPanel(
                          base: _info!,
                          details: _infoDetails,
                          onClose: _closeInfo,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls() {
    final title = _baseArgs.subtitle.isNotEmpty
        ? '${_baseArgs.subtitle} · ${_curTitle ?? ''}'
        : (_curTitle ?? '');

    return Container(
      color: Colors.black38,
      child: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Indietro',
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                  onPressed: _exit,
                ),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
                if (_hasPreviousEpisode)
                  IconButton(
                    icon: _resolvingEpisode
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.skip_previous_rounded,
                            color: Colors.white),
                    tooltip: 'Episodio precedente',
                    onPressed: _resolvingEpisode ? null : _goToPreviousEpisode,
                  ),
                if (_hasNextEpisode)
                  IconButton(
                    icon: _resolvingEpisode
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.skip_next_rounded,
                            color: Colors.white),
                    tooltip: 'Episodio successivo',
                    onPressed: _resolvingEpisode
                        ? null
                        : () {
                            _autoAdvanced = true;
                            _goToNextEpisode();
                          },
                  ),
                IconButton(
                  icon: const Icon(Icons.cast_rounded, color: Colors.white),
                  tooltip: 'Sposta sulla TV',
                  onPressed: () => RemoteCast.instance.moveFromPlayer(
                    context,
                    RemoteCast.playFromArgs(_currentArgs(), _progress.mediaId,
                        _engine.position.inMilliseconds / 1000),
                    exit: _exit,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.info_outline_rounded,
                      color: Colors.white),
                  tooltip: 'Informazioni sul titolo',
                  onPressed: _openInfo,
                ),
                IconButton(
                  icon: const Icon(Icons.tune_rounded, color: Colors.white),
                  tooltip: 'Video, audio e sottotitoli',
                  onPressed: _showTracksSheet,
                ),
              ],
            ),
            const Spacer(),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!widget.args.isLive)
                  IconButton(
                    tooltip: 'Indietro di 10 secondi',
                    iconSize: 40,
                    icon: const Icon(Icons.replay_10_rounded,
                        color: Colors.white),
                    onPressed: () => _seekBy(-10),
                  ),
                // No pause on a live: whoever resumed later would be behind
                // everyone else on the shared stream. The button only shows
                // when it stopped on its own.
                if (!widget.args.isLive || !_engine.playing)
                  IconButton(
                    tooltip: _engine.playing ? 'Pausa' : 'Riproduci',
                    iconSize: 64,
                    icon: Icon(
                      _engine.playing
                          ? Icons.pause_circle_filled_rounded
                          : Icons.play_circle_fill_rounded,
                      color: Colors.white,
                    ),
                    onPressed: () {
                      _playOrPause();
                      _armAutoHide();
                    },
                  ),
                if (!widget.args.isLive)
                  IconButton(
                    tooltip: 'Avanti di 10 secondi',
                    iconSize: 40,
                    icon: const Icon(Icons.forward_10_rounded,
                        color: Colors.white),
                    onPressed: () => _seekBy(10),
                  ),
              ],
            ),
            const Spacer(),
            if (!widget.args.isLive)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                // Scoped rebuild: only the seek bar tracks the ~4 Hz
                // position tick, not the whole transport UI.
                child: StreamBuilder<Duration>(
                  stream: _engine.positionStream,
                  initialData: _engine.position,
                  builder: (context, snap) {
                    final pos = snap.data ?? Duration.zero;
                    final dur = _engine.duration;
                    return PlayerSeekBar(
                      posSec: pos.inMilliseconds / 1000.0,
                      durSec: dur.inMilliseconds > 0
                          ? dur.inMilliseconds / 1000.0
                          : 1.0,
                      skipIntervals: _skipIntervals,
                      focusNode: _seekBarFocusNode,
                      onSeek: (v) {
                        final target =
                            Duration(milliseconds: (v * 1000).round());
                        _engine.seek(target);
                        // Same optimistic target as _seekBy: without it a ±10 s
                        // tap taken while the engine still reports the position
                        // from before the scrub steps from that stale position
                        // (scrub to 40:00, tap +10 s → 20:10).
                        _optimisticSeekTarget = target;
                        _optimisticSeekClearTimer?.cancel();
                        _optimisticSeekClearTimer =
                            Timer(const Duration(milliseconds: 1200), () {
                          _optimisticSeekTarget = null;
                        });
                        _armAutoHide();
                      },
                      onActivity: _armAutoHide,
                    );
                  },
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// True when it moved to another node (the caller then shows no error).
  bool _tryLiveFailover() {
    final failover = _liveFailover;
    if (!widget.args.isLive || failover == null) return false;
    final next = failover.next();
    if (next == null) return false;
    final label = failover.labelOf(next, widget.args.liveSourceLabels);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text('Sorgente non disponibile — passo a «$label»'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ));
    _switchLiveSource(widget.args.liveSources.indexOf(next));
    return true;
  }

  void _switchLiveSource(int i) {
    final id = widget.args.liveSources[i];
    if (id == _curStreamId) return;
    _liveFailover?.switchedTo(id);
    _errorGrace.cancel();
    _engine.pause(); // not the old channel's sound under the loading
    _curStreamId = id;
    if (i < widget.args.liveSourceLabels.length) {
      _curSourceLabel = widget.args.liveSourceLabels[i];
    }
    setState(() {
      _playbackError = null;
      _opened = false;
      _started = false;
    });
    _resumeCoverSafetyTimer?.cancel(); // re-armed by _onReady
    context.read<PlaybackBloc>().add(SelectStreamEvent(
          pluginId: widget.args.livePluginId.isNotEmpty
              ? widget.args.livePluginId
              : widget.pluginId,
          streamId: id,
        ));
  }

  // "Lingua": the language versions of what's playing, when they are
  // separate streams (see playerLanguageOptions). Fetched for the current
  // episode when the tracks sheet opens — GetStreams is cached, the Play
  // asked for the same list moments ago.
  final _languages = PlayerLanguages();
  StateSetter? _tracksSheet; // while the tracks sheet is open
  List<StreamSource> get _langSources => _languages.sources;
  String? get _langFor => _languages.loadedFor;
  String get _langItem =>
      PlayerLanguages.itemOf(_curMediaId, _curEpisodeList, _curEpisodeIndex);

  Future<void> _loadLanguages() async {
    if (widget.args.isLive) return;
    await _languages.load(widget.args.epPluginId, _langItem,
        playing: _curEpisodeList.isEmpty ? _curStreamId : null);
  }

  /// Same title, same position, other language version. A movie's old row
  /// goes from Continue Watching (it's keyed by stream id, i.e. language);
  /// a series' row is replaced by the server on the next save anyway.
  void _switchLanguage(StreamSource src) {
    final old = _curStreamId;
    if (src.id == old) return;
    final at = _lastPos.inSeconds;
    // Silent while the new version resolves; nothing to save meanwhile
    // (_transitioningEpisode, cleared when it opens or fails).
    _transitioningEpisode = true;
    _engine.pause();
    _curStreamId = src.id;
    _curSourceLabel = src.label;
    SourceMemory.remember(
        widget.args.epPluginId, widget.args.parentId, src.label);
    if (widget.args.parentId.isEmpty && old != null && old.isNotEmpty) {
      getIt<MediaRepository>()
          .deleteProgress(providerID: widget.args.epPluginId, playableID: old);
    }
    _reopenCurrent(atSec: at);
  }

  void _showTracksSheet() {
    if (!TapGuard.acquire()) return; // double tap — see tap_guard.dart
    _hideTimer?.cancel();
    _loadLanguages().then((_) {
      if (mounted) _tracksSheet?.call(() {});
    });
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141428),
      showDragHandle: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) {
          _tracksSheet = setSheet;
          // The player route can be torn down (session expiry) while this
          // sheet is open — don't call into a disposed engine.
          if (!mounted) return const SizedBox.shrink();
          final video = _engine.videoTracks;
          final audio = _engine.audioTracks;
          final subs = _engine.subtitleTracks;
          final languages = widget.args.isLive ||
                  (widget.args.directUrl ?? '').isNotEmpty ||
                  _langFor != _langItem
              ? const <StreamSource>[]
              : playerLanguageOptions(_langSources, audioTracks: audio.length);
          Widget tile(String label, bool selected, VoidCallback onTap) =>
              ListTile(
                dense: true,
                leading: Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: selected ? AppTheme.primary : Colors.white38,
                  size: 20,
                ),
                title: Text(label,
                    style: const TextStyle(color: Colors.white, fontSize: 14)),
                onTap: () {
                  onTap();
                  setSheet(() {});
                },
              );
          final liveSources =
              widget.args.isLive ? widget.args.liveSources : const <String>[];
          // "Formato" below is always there for video, so "nothing to pick"
          // only applies to audio-only media now.
          final nothing = widget.args.isAudio &&
              widget.args.isLive &&
              video.length < 2 &&
              audio.length < 2 &&
              subs.isEmpty &&
              liveSources.length < 2;
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                if (nothing)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      'Nessuna traccia alternativa per questo stream.',
                      style: TextStyle(color: Colors.white54),
                    ),
                  ),
                // Live: switch source in place (same as the TV live
                // overlay's "SORGENTI" panel) — a dead feed no longer means
                // backing out to the event sheet to pick another one.
                if (languages.isNotEmpty) ...[
                  const _SheetHeader('Lingua'),
                  for (final src in languages)
                    tile(src.label, src.id == _curStreamId, () {
                      if (!popIfCurrent(ctx)) return;
                      _switchLanguage(src);
                    }),
                ],
                if (liveSources.length > 1) ...[
                  const _SheetHeader('Sorgente'),
                  SourceTreeList(
                    paths: widget.args.liveSourcePaths,
                    labels: List.generate(
                        liveSources.length,
                        (i) => i < widget.args.liveSourceLabels.length
                            ? widget.args.liveSourceLabels[i]
                            : ''),
                    current: liveSources.indexOf(_curStreamId ?? ''),
                    dense: true,
                    onPick: (i) {
                      if (!popIfCurrent(ctx)) return;
                      _switchLiveSource(i);
                    },
                  ),
                ],
                if (video.length > 1) ...[
                  const _SheetHeader('Qualità video'),
                  for (final t in video)
                    tile(t.label, t.id == _engine.activeVideoTrack?.id,
                        () => _engine.selectVideoTrack(t)),
                ],
                if (audio.length > 1) ...[
                  const _SheetHeader('Audio'),
                  for (final t in audio)
                    tile(t.label, t.id == _engine.activeAudioTrack?.id, () {
                      _engine.selectAudioTrack(t);
                      // Remember this choice so a later resume (or the next
                      // episode) keeps the same language instead of falling
                      // back to the device locale.
                      _progress.rememberAudioTrack(t.label);
                    }),
                ],
                if (subs.isNotEmpty) ...[
                  const _SheetHeader('Sottotitoli'),
                  tile('Nessuno', _engine.activeSubtitleTrack == null, () {
                    _progress.subtitlesPicked();
                    _engine.selectSubtitleTrack(null);
                  }),
                  for (final t in subs)
                    tile(t.label, t.id == _engine.activeSubtitleTrack?.id, () {
                      _progress.subtitlesPicked();
                      _engine.selectSubtitleTrack(t);
                    }),
                ],
                if (!widget.args.isAudio) ...[
                  const _SheetHeader('Formato'),
                  for (final m in VideoViewMode.values)
                    tile(m.label, videoViewMode.value == m,
                        () => videoViewMode.value = m),
                ],
                // On-demand only (podcasts included) — on live the
                // live-sync owns the rate. See playback_speed.dart.
                if (!widget.args.isLive) ...[
                  const _SheetHeader('Velocità'),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final v in kPlaybackSpeeds)
                          ChoiceChip(
                            label: Text(playbackSpeedLabel(v)),
                            selected: (_engine.speed - v).abs() < 0.001,
                            onSelected: (_) {
                              _engine.setSpeed(v);
                              setSheet(() {});
                            },
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    ).whenComplete(() {
      _tracksSheet = null;
      _armAutoHide();
    });
  }
}

class _SheetHeader extends StatelessWidget {
  final String text;
  const _SheetHeader(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
        child: Text(text.toUpperCase(),
            style: const TextStyle(
                color: AppTheme.primary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: .8)),
      );
}

class _LoadingOverlay extends StatelessWidget {
  final PlaybackState state;
  final VoidCallback onBack;
  final Widget background;
  const _LoadingOverlay(
      {required this.state,
      required this.onBack,
      this.background = const ColoredBox(color: Colors.black)});

  @override
  Widget build(BuildContext context) {
    String label = 'Caricamento…';
    if (state is FetchingStreams) label = 'Ricerca sorgenti…';
    if (state is ResolvingMediaStream) label = 'Risoluzione stream…';
    if (state is PlaybackResolveProgress) {
      label = (state as PlaybackResolveProgress).message;
    }
    if (state is PlaybackRetrying) {
      final r = state as PlaybackRetrying;
      label = 'Nuovo tentativo ${r.attempt}/${r.of}…';
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        background,
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(color: Colors.white),
              const SizedBox(height: 16),
              Text(label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70)),
            ],
          ),
        ),
        SafeArea(
          child: Align(
            alignment: Alignment.topLeft,
            child: IconButton(
              tooltip: 'Indietro',
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: onBack,
            ),
          ),
        ),
      ],
    );
  }
}

class _ErrorOverlay extends StatelessWidget {
  final String message;
  final VoidCallback onBack;
  final VoidCallback? onRetry;

  /// Another attempt is planned (see PlaybackAutoRetry).
  final bool retrying;
  const _ErrorOverlay(
      {required this.message,
      required this.onBack,
      this.onRetry,
      this.retrying = false});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                  retrying
                      ? Icons.wifi_off_rounded
                      : Icons.error_outline_rounded,
                  color: retrying ? Colors.white70 : const Color(0xFFFF5252),
                  size: 48),
              const SizedBox(height: 14),
              Text(
                retrying
                    ? 'Riproduzione interrotta'
                    : 'Riproduzione non riuscita',
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                  retrying
                      ? 'La sorgente non risponde: riprovo da solo tra poco.'
                      : friendlyPlaybackError(message),
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 13)),
              const SizedBox(height: 18),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton(
                      onPressed: onBack,
                      style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white),
                      child: const Text('Indietro')),
                  if (onRetry != null) ...[
                    const SizedBox(width: 10),
                    FilledButton.icon(
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Riprova')),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Playback taken over by another device (contract "One device playing
// per profile") ──────────────────────────────────────────────────────────
// Pre-play ABORTED ("Guarda qui"/"Annulla") and mid-playback take-over
// ("Riprendi qui"/"Esci") share this one overlay, only the message/labels
// differ — see _onPlaybackTakenOver and the PlaybackPlayingElsewhere
// BlocListener branch above.

class _TakeoverPrompt {
  final String message;
  final String actionLabel;
  final String backLabel;
  final VoidCallback onAction;
  final IconData icon;
  const _TakeoverPrompt({
    required this.message,
    required this.actionLabel,
    required this.backLabel,
    required this.onAction,
    this.icon = Icons.devices_rounded,
  });
}

class _TakeoverOverlay extends StatelessWidget {
  final _TakeoverPrompt prompt;
  final VoidCallback onBack;
  const _TakeoverOverlay({required this.prompt, required this.onBack});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(prompt.icon, color: Colors.white70, size: 48),
              const SizedBox(height: 14),
              Text(prompt.message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 15)),
              const SizedBox(height: 18),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton(
                      onPressed: onBack,
                      style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white),
                      child: Text(prompt.backLabel)),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                      onPressed: prompt.onAction,
                      icon: const Icon(Icons.login_rounded),
                      label: Text(prompt.actionLabel)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
