// Part of playback_screen.dart — split out for readability (plan 2e). The
// library file holds the shared imports and the PlaybackScreen entry point
// (resolves PlaybackArgs from the GoRouter extra); private identifiers are
// shared across all parts. _PlaybackViewState is still one large class —
// candidate for a real refactor (D-pad / resume / skip mixins) later.
part of '../playback_screen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// View
// ─────────────────────────────────────────────────────────────────────────────

class _PlaybackView extends StatefulWidget {
  final String pluginId;
  final String mediaId;
  final PlaybackArgs args;

  const _PlaybackView({
    required this.pluginId,
    required this.mediaId,
    required this.args,
  });

  @override
  State<_PlaybackView> createState() => _PlaybackViewState();
}

class _PlaybackViewState extends State<_PlaybackView> {
  // Not `final`: _restartPlayerInPlace() disposes and rebuilds this from
  // scratch (new BetterPlayerController → new native player → new Surface)
  // as a last-resort recovery for a frozen live picture that a mere re-open
  // can't fix (see _restartPlayerInPlace).
  late PlayerEngine _engine;

  // A live can't be paused: its sound can at least go off (the live
  // overlay's "Muto"). Re-applied to the engine a "Riavvia" builds.
  bool _muted = false;
  void _toggleMute() {
    setState(() => _muted = !_muted);
    _engine.setVolume(_muted ? 0 : 100);
    _remoteMaybeChanged();
  }

  late final PlayerUiCubit _uiCubit;
  // Read once from settings in initState, reused verbatim by
  // _restartPlayerInPlace so a manual restart doesn't have to re-read
  // SettingsRepository or duplicate the lowPowerUi clamp.
  late final int _bufferSec;
  // Guards _ensureEngineInitialized so the native player setup runs exactly
  // once per engine instance — see that method. _restartPlayerInPlace
  // initializes its replacement _engine itself and keeps this true.
  bool _engineInitialized = false;

  // Lets _onKey hand D-pad focus into whichever overlay is on screen the
  // moment it's revealed — otherwise the screen-level Focus below keeps
  // every subsequent key press (see _onKey).
  final _overlayKey = GlobalKey<PlayerOverlayState>();
  final _liveOverlayKey = GlobalKey<PlayerLiveOverlayState>();
  final _settingsPanelKey = GlobalKey<PlayerSettingsPanelState>();
  // The info panel ((i) button / remote Info key): what is playing, with the
  // video going on beside it. [_infoDetails] completes it from the plugin.
  PlayerInfo? _info;
  Future<PlayerInfo>? _infoDetails;
  final _skipIntroKey = GlobalKey<SkipIntroButtonState>();
  final _nextEpisodeKey = GlobalKey<_NextEpisodeBannerState>();
  final _errorOverlayKey = GlobalKey<_InPlayerErrorOverlayState>();
  final _takeoverOverlayKey = GlobalKey<_TakeoverOverlayState>();

  // ── Volume ─────────────────────────────────────────────────────────────────
  double _volume = 100.0;

  // ── Subtitle config — initial values come from SettingsRepository in
  // initState (fallback defaults below only apply before that runs) ────────
  late final SettingsRepository _settings;
  double _subtitleFontSize = 32.0;
  Color _subtitleColor = Colors.white;
  bool _subtitleBgEnabled = true;
  double _subtitleBottomPadding = 80.0;

  // ── Playback lifecycle ─────────────────────────────────────────────────────
  bool _playbackReady = false;
  bool _videoStarted = false;
  // Live with several nodes: on a failure that won't recover, move to the
  // next node instead of the error page (live_failover.dart).
  LiveFailover? _liveFailover;
  // Web builds (Tizen, webOS): title/artwork and play/pause/±10s/episode
  // keys in the system's media controls. No-op on Android TV.
  final _mediaSession = PlayerMediaSession();
  // The first frame of this player has been seen — a later cover is an
  // episode switch, not the opening Play (see PlayerLoadingBackdrop.notice).
  bool _videoStartedOnce = false;
  // Resume-from-timestamp — see ResumeSeekController (shared with mobile/
  // desktop/web) for the confirm-and-retry algorithm this delegates to.
  // Reassigned in _resolveEpisodeAt on every episode switch, same as
  // mobile/desktop's own PlaybackProgress instance.
  late ResumeSeekController _resumeSeek;
  // Forces _videoStarted true if the resume seek (or its confirmation)
  // never lands within kResumeCoverSafetyTimeout — see _onPosition's
  // "Primo frame" check and _startPlayback, which (re)arms this on every
  // open(). Never left running once _videoStarted actually flips (cancelled
  // there), so it can't fire late against a *later* episode's own state.
  Timer? _resumeCoverSafetyTimer;
  // isLive never runs it — see ProgressHeartbeat.
  late final _heartbeat = ProgressHeartbeat(
    isLive: widget.args.isLive,
    onSave: () {
      if (mounted) _saveProgress();
    },
  );
  // TV-only — see _onAppLifecycle's own doc. Armed while backgrounded,
  // releases the single-device playback lease if the background lasts
  // longer than kBackgroundReleaseTimeout.
  Timer? _backgroundReleaseTimer;
  final _errorGrace = ErrorGrace();
  // Same as the phone player: a title cut off WHILE it was playing goes on by
  // itself once the source is back, without anyone pressing "Riprova".
  final _autoRetry = PlaybackAutoRetry();
  bool _interrupted = false;
  DateTime? _stoppedAt;
  // Where playback got to in this stream. Not _lastEnginePos: that falls back
  // to 0 at every reopen, so a second attempt would restart from the top.
  Duration _lastPos = Duration.zero;
  // Catches the case a plain error/buffering event never covers — ExoPlayer
  // (or mpv) reporting playing=true with no error at all while the position
  // has genuinely stopped advancing (e.g. an HLS live edge blip that lands
  // ExoPlayer in STATE_IDLE without ever surfacing an exception), or stuck
  // buffering indefinitely. Was live-only (2026-09) until an audit found
  // VOD had the identical failure mode with *no* recovery at all — "often a
  // buffer, then it just freezes, forcing a manual resume" was that gap, not
  // a one-off. See _armStallWatchdog for the recovery this drives.
  Timer? _stallWatchdog;
  int _stallStrikes = 0;
  // Last resolved stream (url/headers), kept only so _restartPlayerInPlace
  // can reopen the same source after rebuilding the engine — nothing else
  // reads these.
  String? _lastStreamUrl;
  Map<String, String> _lastStreamHeaders = const {};
  StreamFormat _lastStreamFormat = StreamFormat.auto;
  // Same reasoning as PlayerOverlayState._optimisticSeekTarget: the reported
  // position lags a seek() call, so two fast arrow presses on the raw D-pad
  // handler (as opposed to the seek bar / skip buttons, which track this
  // themselves) would otherwise both read the same stale position and
  // collapse into a single 10s step.
  Duration? _optimisticSeekTarget;
  Timer? _optimisticSeekClearTimer;
  // ←/→ with the controls hidden (see RemoteSeek): the target while a key is
  // held, shown in a small chip; committed on key up — or by this timer, for
  // remotes (HDMI-CEC) that lose the key up.
  final _remoteSeek = RemoteSeek();
  Timer? _remoteSeekCommit;
  Duration? _remoteSeekPreview;
  // Diff state for _onEngineChanged (the engine notifies on every value
  // change; we only act on the transitions the screen cares about).
  Duration _lastEnginePos = Duration.zero;
  bool _lastEnginePlaying = false;
  bool _lastBuffering = false;
  double _lastBufferPct = 0;

  // ── In-player error ────────────────────────────────────────────────────────
  String? _playbackError;
  // Non-null shows _TakeoverOverlay instead of every other overlay (see
  // build()) — contract "One device playing per profile", either the
  // pre-play ABORTED prompt (PlaybackPlayingElsewhere, "Guarda qui") or a
  // mid-playback take-over (_onPlaybackTakenOver, "Riprendi qui"). Never
  // auto-dismissed or retried — only the user's own tap on either button
  // clears it.
  _TakeoverPrompt? _takeoverPrompt;
  final _stillWatching = StillWatchingGuard();
  // Wall-clock of the last position tick. An error while the stream is in
  // fact still advancing (segment fetch that retried and succeeded, an
  // end-file for a discarded variant, …) must not blank the screen — the
  // error page "flashes then the video starts". Every error now goes
  // through a grace timer that checks this before showing anything.
  // Seeded by _armStallWatchdog() too, so before the first frame it reads as
  // "time since arm" — see _sawProgress and the watchdog tick below. Seeding
  // it is safe for the grace timer above: the seed is always older than the
  // error's own firedAt.
  DateTime? _lastProgressAt;

  /// True once _onPosition has ticked for real. Until then the stall watchdog
  /// is measuring a stream that has never reached its first frame.
  bool _sawProgress = false;

  /// The never-started recovery fires once per arm, never in a re-resolve
  /// loop on the same dead source.
  bool _stallRecoveredBeforeFirstFrame = false;
  String? _pendingErrorText;

  // ── Skip markers ─────────────────────────────────────────────────────
  List<SkipInterval> _skipIntervals = [];
  SkipInterval? _activeSkip;
  bool _skipDismissed = false;
  // The profile's "autoplay" choices; _skipLeft: the seconds counted on
  // «Salta sigla» before it skips by itself.
  late final _autoplay = PlayerAutoplay(getIt<SettingsRepository>(),
      enabled: !widget.args.isLive && !widget.args.isAudio);
  int? _skipLeft;
  // The user closed the next-episode banner for this episode.
  bool _nextEpisodeDismissed = false;

  // ── Episode navigation (mutabile durante la sessione) ─────────────────────
  late int _currentEpisodeIndex;
  late int _currentSeasonIndex;
  // The series' season directories in order and their labels — what a season
  // crossing needs (episode_nav.dart's stepToAdjacentSeason). Seeded from the
  // launch args and backfilled by _resolveSeasonsIfMissing when the launch
  // didn't carry them: a Continue Watching resume knows only the episode, so
  // reading widget.args here kept the player on the one season its rebuilt
  // list covers, with no "Prossimo episodio" past its last entry.
  late List<String> _allSeasonIds;
  late List<String> _allSeasonLabels;
  late String _currentMediaId;
  // The stream (source) id actually playing — GetStreams' per-source id,
  // which carries the language. What Continue Watching stores ([_cwId]) and
  // what retry/watchdog/"Riprendi qui" re-resolve, so neither a resume nor a
  // recovery silently switches language. See source_continuity.dart. Null
  // until known.
  String? _currentStreamId;
  String get _cwId => _currentStreamId ?? _currentMediaId;
  // Remembered audio track for multi-audio streams — shared with mobile/
  // desktop (audio_lang_pref.dart). TV used to always start in the device
  // locale's language.
  // Forced subtitles follow the language heard (forced_subtitles.dart).
  final _forcedSubs = ForcedSubtitles();
  late final _audioPref = AudioLangPref(
      () => (pluginId: widget.args.epPluginId, seriesId: widget.args.parentId));
  late String _currentSourceLabel;
  late String? _currentTitle;
  late List<String> _currentEpisodeList;
  late List<String> _currentEpisodeTitles;
  // Parallel to _currentEpisodeList — see PlaybackArgs.episodeThumbs and
  // episode_poster.dart's posterForEpisode(). Continue Watching used to keep
  // showing whichever episode's thumbnail (`widget.args.poster`) the session
  // started on, frozen for the whole binge/auto-advance run — this is what
  // lets it track the *current* episode instead.
  late List<String> _currentEpisodeThumbs;
  // Parallel to _currentEpisodeList — the real "S{x} · E{y}" numbers, not
  // the list index. See PlaybackArgs.episodeNumbers/seasonNumbers and
  // episode_poster.dart's numberForEpisode().
  late List<int> _currentEpisodeNumbers;
  late List<int> _currentSeasonNumbers;
  // Engine-agnostic and shared verbatim with mobile/desktop/web — see
  // episode_prefetch.dart.
  late final _prefetcher = EpisodePrefetcher(
      repo: getIt<MediaRepository>(), pluginId: widget.args.epPluginId);
  // Series name for the continue-watching card's overline. Prefer the value
  // the caller passed (args.showTitle); when it's missing — e.g. resuming
  // from a continue-watching entry that predates this, or the /episode/
  // detail path — fall back to a one-shot GetDetails(parentId) lookup so the
  // card still gets a series name instead of just the episode title.
  String _showTitle = '';
  // Series id + series synopsis for the continue-watching card/hero. Like
  // _showTitle, prefer what the caller passed; when a launch path omitted
  // them (details/direct-play, an /episode/ deep link) a one-shot lookup
  // fills them in so the stored CW entry is complete.
  String _parentId = '';
  // This title's slot in the per-content "Formato" memory — see
  // content_view_mode.dart. Null for live (no Continue Watching row).
  Object? _viewModeToken;
  String _plot = '';
  // Also part of the continue-watching card/hero metadata. Same rule as
  // _plot/_showTitle: seeded from args, backfilled by the one-shot
  // GetDetails(parentId) when a launch path (browse list, a CW resume, an
  // /episode/ link) didn't carry them — so _saveProgress always writes a
  // complete row and the hero doesn't lose its rating/genres/year chips
  // after the in-session detail cache is gone.
  double _rating = 0;
  List<String> _genres = const [];
  int _year = 0;
  // This episode's real length, refreshed on every in-place switch — the twin
  // of mobile/desktop's _curDurationSeconds. widget.args.durationSeconds is
  // the *launch* episode's and both the seek bar's known-length floor and the
  // Info panel read it, so leaving it alone would keep the first episode's
  // length on screen for the whole session. null = unknown, falls back to the
  // launch value (same fallback chain PlaybackArgs.copyWith gives the other
  // three players).
  int? _currentDurationSeconds;

  /// This episode's known length: its own once switched, the launch
  /// episode's until then.
  int get _knownDurationSeconds =>
      _currentDurationSeconds ?? widget.args.durationSeconds;
  bool _resolvingEpisode = false;
  // True from the moment _resolveEpisodeAt commits to switching episode
  // until the new stream is confirmed open (_onPosition/_saveProgress can
  // trust _currentMediaId again). Guards the heartbeat/dispose save and the
  // end-of-title cleanup against firing in that window — same audit finding
  // as mobile/desktop/web: a 15s tick landing while _engine.
  // stop() was still mid-reset wrote the wrong identity/position pairing.
  bool _transitioningEpisode = false;
  bool _autoAdvanced = false;
  // Continue Watching bookkeeping shared with the other 3 players
  // (cw_progress.dart). Its "cleared" flag is reset whenever
  // `_currentMediaId` changes.
  late final ContinueWatchingTracker _cw = ContinueWatchingTracker(
    snapshot: _cwSnapshot,
    isLive: widget.args.isLive,
    enabled: widget.args.keepsProgress,
    onPlaybackElsewhere: _onPlaybackTakenOver,
    onWrite: _trackViewMode,
  );

  @override
  void initState() {
    super.initState();
    _stillWatching.attach();
    AudioController.instance.pauseForVideo();
    RemoteReceiver.instance.attachPlayer(_remote);
    final args = widget.args;
    perf('screen: initState (live=${args.isLive}, lowPower=$lowPowerUi)');

    // Silence the home's 30s plugin-status poll for the whole playback
    // session — see PluginBloc.pausePolling.
    getIt<PluginBloc>().pausePolling();

    _settings = getIt<SettingsRepository>();
    _subtitleFontSize = _settings.getSubtitleFontSize();
    _subtitleColor = _settings.getSubtitleColor();
    _subtitleBgEnabled = _settings.getSubtitleBgEnabled();
    _subtitleBottomPadding = _settings.getSubtitleBottomPadding();

    _uiCubit = PlayerUiCubit();
    // The controls going away hand focus to the prompt they left it to.
    var shown = _uiCubit.state.overlayVisible;
    _uiCubit.stream.listen((s) {
      final hidden = shown && !s.overlayVisible && !s.settingsOpen;
      shown = s.overlayVisible;
      if (hidden && mounted && _promptUp && _info == null) _focusPrompt();
    });
    // `episodeIndex` defaults to -1 ("unknown"). With a populated episode
    // list that sentinel makes `_hasNextEpisode` read true and
    // `_goToEpisode(idx + 1)` jump to index 0 — i.e. "next episode" replays
    // the current one. Clamp into the list when we have one; keep -1 (inert:
    // `-1 < -1` is false) when the list is empty and the resolver will fill
    // both together later.
    _currentEpisodeIndex = args.episodeList.isEmpty
        ? args.episodeIndex
        : args.episodeIndex.clamp(0, args.episodeList.length - 1);
    _currentSeasonIndex = args.seasonIndex;
    _allSeasonIds = args.allSeasonIds;
    _allSeasonLabels = args.allSeasonLabels;
    _currentMediaId = widget.mediaId;
    final launchStream = args.directStreamId;
    if (launchStream != null && launchStream.isNotEmpty) {
      _currentStreamId = launchStream;
    }
    _currentSourceLabel = args.sourceLabel;
    if (args.isLive) {
      _liveFailover = LiveFailover(args.liveSources,
          current: _currentStreamId ?? widget.mediaId);
    }
    _currentTitle = args.title;
    _currentEpisodeList = args.episodeList;
    _currentEpisodeTitles = args.episodeTitles;
    _currentEpisodeThumbs = args.episodeThumbs;
    _currentEpisodeNumbers = args.episodeNumbers;
    _currentSeasonNumbers = args.seasonNumbers;
    _showTitle = args.showTitle;
    _parentId = args.parentId;
    if (!args.isLive) {
      // Before the first frame: the engine view reads videoViewMode.
      _viewModeToken = contentViewModes.open(
        pluginId: args.epPluginId,
        parentId: args.parentId,
        ids: [widget.mediaId, if (launchStream != null) launchStream],
      );
    }
    _plot = args.plot;
    _rating = args.rating;
    _genres = args.genres;
    _year = args.year;
    _resumeSeek =
        ResumeSeekController(targetSec: args.seekTo, isLive: args.isLive);

    // Two separate knobs in Preferenze: a bigger cushion for VOD, a smaller
    // one for live so it isn't stuck buffering a long pre-roll before the
    // picture appears. Under "hardware modesto" cap both harder — these
    // boxes have ~1 GB shared with the OS and the lowmemorykiller is active
    // during playback.
    final chosenSec = args.isLive
        ? _settings.getLiveBufferSec()
        : _settings.getVodBufferSec();
    _bufferSec =
        appliedReserveSec(chosenSec, live: args.isLive, lowPower: lowPowerUi);
    perf('screen: buffer reserve chosen=${chosenSec}s applied=${_bufferSec}s'
        '${_bufferSec != chosenSec ? ' (hardware modesto cap)' : ''}');

    // _engine.create() is a plain Dart object (no native call) — safe here.
    // _engine.initialize() is NOT: on Android it synchronously spins up a
    // BetterPlayerController, which the plugin's native side answers by
    // allocating a real Surface/SurfaceTexture right away (BetterPlayer.kt's
    // init block), independently of whether buildView()'s widget is even in
    // the tree yet (it returns SizedBox.shrink() until _controller exists,
    // but the native side doesn't know or care about that). Deliberately
    // deferred to _ensureEngineInitialized(), called from _startPlayback
    // instead of here — see that method for why.
    _engine = PlayerEngine.create();
    _engine.onError = _onEngineError;
    _engine.onVideoFrozen = _onVideoFrozen;
    _engine.addListener(_onEngineChanged);
    perf('screen: engine created (${_engine.runtimeType})');

    // isLive skips this on purpose even for the single-device-lease
    // heartbeat's sake — see PlaybackProgress's class doc
    // ("Why every screen's 15s heartbeat still skips live streams").
    _heartbeat.start();
    // Unlike mobile/desktop/web, TV never listened for the app going to
    // background at all — the only saves were this 15s heartbeat and
    // dispose() (which only runs when the route itself is torn down, not
    // when the OS backgrounds the app while it stays alive underneath, e.g.
    // the remote's Home button). On a low-RAM Android TV box the process can
    // be reclaimed while backgrounded, losing everything since the last
    // heartbeat tick with nothing to catch it — audit finding.
    // Same pattern already in production on the other 3 platforms.
    AppLifecycleReactor.instance.state.addListener(_onAppLifecycle);
    _armStallWatchdog();

    _resolveSeriesMetaIfMissing().whenComplete(() {
      if (mounted) _resolveEpisodeListIfMissing();
    });
  }

  // ── Engine event fan-out ───────────────────────────────────────────────────

  void _onEngineChanged() {
    if (!mounted) return;
    _remoteMaybeChanged();
    final pos = _engine.position;
    if (pos != _lastEnginePos) {
      _lastEnginePos = pos;
      _onPosition(pos);
    }
    final playing = _engine.playing;
    if (playing != _lastEnginePlaying) {
      _lastEnginePlaying = playing;
      _onPlayingChanged(playing);
    }
    // One-shot per stream (no-op once applied) — audio tracks are only
    // known a moment after playback starts, so check on every tick until
    // they are. Same as the mobile/desktop players.
    if (playing) {
      // The engine rebuilds its track lists on every read, so stop asking
      // once the preference has been applied (this tick is ~8-9/s on Android).
      if (!_audioPref.isDone) {
        final t =
            _audioPref.pick(_engine.audioTracks, _engine.activeAudioTrack);
        if (t != null) _engine.selectAudioTrack(t);
      }
      _forcedSubs.apply(_engine, _currentSourceLabel);
    }
    if (!_uiCubit.isClosed) {
      final b = _engine.buffering;
      if (b != _lastBuffering) {
        _lastBuffering = b;
        _uiCubit.setBuffering(b);
      }
      final bp = _engine.bufferedPercent;
      if ((bp - _lastBufferPct).abs() >= 1) {
        _lastBufferPct = bp;
        _uiCubit.setBufferingPercent(bp);
      }
    }
    final v = _engine.volume;
    if ((v - _volume).abs() > 0.5) setState(() => _volume = v);
  }

  void _onPlayingChanged(bool playing) {
    if (!playing) _stoppedAt = DateTime.now();
    // A transient error (common on live streams: manifest/segment fetch
    // failing once before the connection stabilizes) can recover on its own
    // a moment later — "playing" reporting true again is the strongest
    // signal that happened. Without clearing it here, _InPlayerErrorOverlay
    // stays up forever blocking a stream that works underneath it.
    if (playing && (_playbackError != null || _pendingErrorText != null)) {
      _errorGrace.cancel();
      _pendingErrorText = null;
      if (_playbackError != null) setState(() => _playbackError = null);
    }
    // Explicit for every mode, not just audio. Video used to lean on
    // BetterPlayerConfiguration's own `allowedScreenSleep: false` alone —
    // that only holds a wake lock, which doesn't stop an Android TV
    // launcher's own idle screensaver/dim policy the way `WakelockPlus`'s
    // FLAG_KEEP_SCREEN_ON does; the mpv desktop backend had nothing at all.
    if (playing) {
      WakelockPlus.enable();
    } else {
      WakelockPlus.disable();
    }
    if (playing || widget.args.isLive) return;
    _saveProgress();
  }

  void _onEngineError(String err) {
    if (kDebugMode) debugPrint('[player] error: $err');
    if (!mounted) return;
    // The proxy answers segment/playlist/key requests with HTTP 409 the
    // instant another device takes over this profile's single-device
    // playback lease (contract "One device playing per profile") — the
    // engine backends surface it as generic playback-error text (see
    // profile_lease_conflict.dart). Unlike a transient decode/network error,
    // this is never going to self-recover (the lease stays elsewhere until
    // someone explicitly takes it back), so it skips the grace window
    // entirely and goes straight to the same take-over prompt a mid-
    // playback playback_elsewhere heartbeat gets — no "Riprova", no
    // watchdog, ever, for this one.
    if (looksLikeProfileLeaseConflict(err)) {
      _onPlaybackTakenOver('');
      return;
    }
    // The engine drops "playing" together with the error, before or after
    // telling us: what counts is the state it was in until then. A stop older
    // than that is the user's pause.
    final stopped = _stoppedAt;
    if (_lastEnginePlaying ||
        (stopped != null &&
            DateTime.now().difference(stopped) < const Duration(seconds: 3))) {
      _interrupted = _lastPos > Duration.zero && !looksLikeDecoderError(err);
    }
    // Never blank the screen synchronously. An error is very often one
    // failed segment/manifest fetch the player then retries successfully.
    // Hold the message and let the grace timer decide: it only surfaces if,
    // after the window, playback is still stopped AND no position tick has
    // landed since. The playing / _onPosition paths cancel it the instant
    // the stream proves it's alive.
    setState(() => _pendingErrorText = 'Errore riproduzione: $err');
    final firedAt = DateTime.now();
    _errorGrace.cancel();
    _errorGrace.arm(() {
      if (!mounted) return;
      final progressed =
          _lastProgressAt != null && _lastProgressAt!.isAfter(firedAt);
      if (_engine.playing || progressed) {
        setState(() => _pendingErrorText = null);
        return;
      }
      if (_tryLiveFailover()) return;
      setState(() {
        _playbackError = _pendingErrorText;
        _scheduleAutoRetry();
      });
      // Root Focus(autofocus:true) at Scaffold level already holds real
      // focus in this scope by now, same as the skip-intro/next-episode
      // banners above — the Riprova button's own autofocus is a no-op
      // without this (TV: the error was there but D-pad couldn't reach it).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _errorOverlayKey.currentState?.requestInitialFocus();
      });
    });
  }

  // ── Going on by itself after an interruption ───────────────────────────

  void _scheduleAutoRetry() {
    if (!_interrupted || _takeoverPrompt != null) return;
    _autoRetry.schedule(_runAutoRetry, at: _lastPos);
  }

  void _runAutoRetry() {
    if (!mounted || _takeoverPrompt != null || _resolvingEpisode) return;
    // Recovered, or moved on to something else, in the meantime.
    if (_playbackError == null) return;
    // Nothing starts playing behind another app.
    if (AppLifecycleReactor.instance.isBackgrounded) {
      _autoRetry.postpone(_runAutoRetry);
      return;
    }
    perf('screen: auto retry at ${_lastPos.inSeconds}s');
    _reopenAfterError();
  }

  /// Another title, source or device: what was interrupted is over.
  void _forgetInterruption() {
    _autoRetry.reset();
    _interrupted = false;
  }

  /// Reopens where playback actually got to before the error, not at
  /// widget.args.seekTo — that's immutable, the resume point this SCREEN was
  /// first opened with. It's used only when nothing has ticked yet for this
  /// stream (a failure before the very first frame).
  void _reopenAfterError() {
    _autoRetry.cancel();
    setState(() {
      _playbackError = null;
      _pendingErrorText = null;
    });
    final sameTitle = _currentMediaId == widget.mediaId;
    final retrySec = _lastPos > Duration.zero
        ? _lastPos.inSeconds
        : (sameTitle ? widget.args.seekTo : 0);
    // Re-armed with the same target, same pattern as _onPlaybackTakenOver's
    // "Riprendi qui" — otherwise _startPlayback's engine.open() call would
    // still honour whatever stale target this controller was built with
    // (possibly already _confirmed from earlier in the session, which skips
    // seeking entirely).
    _resumeSeek =
        ResumeSeekController(targetSec: retrySec, isLive: widget.args.isLive);
    final direct = sameTitle ? widget.args.directUrl : null;
    if (direct != null && direct.isNotEmpty) {
      context.read<PlaybackBloc>().add(UseDirectUrlEvent(
          url: direct,
          httpHeaders: widget.args.directUrlHeaders,
          format: widget.args.directUrlFormat));
    } else {
      _reresolveCurrent(startSec: widget.args.isLive ? 0 : retrySec);
    }
  }

  // ── Live node switch (manual, or automatic on failure) ─────────────────

  void _switchLiveSourceTo(String srcId) {
    _liveFailover?.switchedTo(srcId);
    _errorGrace.cancel();
    _engine.pause(); // not the old channel's sound under the loading
    setState(() {
      _pendingErrorText = null;
      _playbackError = null;
      _playbackReady = false;
      _videoStarted = false;
    });
    context.read<PlaybackBloc>().add(SelectStreamEvent(
          pluginId: widget.args.livePluginId.isNotEmpty
              ? widget.args.livePluginId
              : widget.pluginId,
          streamId: srcId,
        ));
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
        duration: const Duration(seconds: 4),
      ));
    _switchLiveSourceTo(next);
    return true;
  }

  // ── Playback taken over by another device ──────────────────────────────
  //
  // Contract "One device playing per profile": once another device takes
  // over, this one learns it either via a 409 from the proxy (_onEngineError
  // above, mid-segment-fetch) or via playback_elsewhere on its own next
  // UpdateProgress (_checkElsewhere, every 15s heartbeat) — either way it
  // ends up here. No automatic retry/watchdog/take-back, ever: the only way
  // out is the user's own explicit choice, so two devices never fight over
  // the lease by themselves.
  void _onPlaybackTakenOver(String playingOn) {
    if (!mounted || _takeoverPrompt != null) return; // already showing
    _forgetInterruption();
    _errorGrace.cancel();
    _stallWatchdog?.cancel();
    _pendingErrorText = null;
    final resumePos = _engine.position;
    _engine.pause();
    // Best-effort — records exactly where this device stopped, so whichever
    // device resumes next (including this one, via "Riprendi qui") starts
    // from the right spot. Already covered for the playback_elsewhere path
    // (the heartbeat that revealed it just saved this same position), this
    // matters mainly for the 409 path, which never got to save anything.
    _saveProgress();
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
          _cw.rearmElsewhere(); // a fresh attempt can trip it again
          // Re-armed to resume-seek at resumePos instead of wherever this
          // instance's own target already landed/confirmed long ago —
          // _startPlayback (run once the resolve below completes) reads
          // this same field, same as any episode switch's own rebuild, just
          // with this position instead of 0.
          _resumeSeek = ResumeSeekController(
              targetSec: resumePos.inSeconds, isLive: widget.args.isLive);
          _reresolveCurrent(
              startSec: widget.args.isLive ? 0 : resumePos.inSeconds,
              takeOver: true);
        },
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _takeoverOverlayKey.currentState?.requestInitialFocus();
    });
  }

  // ── Stall watchdog (live + VOD) ──────────────────────────────────────────
  //
  // Neither better_player_plus (ExoPlayer) nor libmpv is guaranteed to tell
  // us when a stream dies: a brief network blip (at an HLS live edge, or
  // just a slow mycelium/CDN segment fetch on a film) can land ExoPlayer in
  // STATE_IDLE without ever emitting bufferingStart or a catchable exception
  // (BehindLiveWindowException goes unhandled upstream), or simply leave it
  // sitting in STATE_BUFFERING forever with nothing to time it out. `playing`
  // then keeps reading true (or buffering keeps reading true) and `position`
  // simply stops advancing — nothing above this ever notices on its own,
  // which is exactly the "no buffering shown, video just freezes" symptom
  // reported for live sport, AND (2026-10 audit) the "often a buffer, then
  // it just stops, forcing a manual resume" reported for ordinary
  // films/series — this watchdog only ever armed for live until then, so
  // VOD had zero automatic recovery for the identical failure. Wall-clock
  // time since the last real position tick (_onPosition, only ever called
  // when the position actually changed) is the one signal that can't be
  // silently skipped.
  //
  // Two escalating tiers, both already-existing recovery paths (nothing new
  // to get subtly wrong): a cheap pause/play nudge first — fixes a renderer
  // merely stuck on a stale internal state — then, if that didn't bring
  // progress back, the same fresh-URL reopen the "Riprova" button triggers
  // by hand (for VOD, at the last known position — see onRetry's own doc on
  // why that must never be widget.args.seekTo). This does *not* cover a
  // frozen picture with audio/position still advancing (the Amlogic-style
  // dead-Surface freeze) — there is no engine-agnostic signal here to detect
  // that case; see _restartPlayerInPlace for the manual fallback.
  void _armStallWatchdog() {
    _stallWatchdog?.cancel();
    // Seed the baseline: _onPosition only ever fires once the position
    // actually changes, so a stream that never reaches its first frame emits
    // nothing and the tick below used to bail out on `last == null` forever —
    // a dead source left the spinner up with no recovery and no error.
    _lastProgressAt ??= DateTime.now();
    _stallWatchdog = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted) return;
      // Before any position at all the pre-first-frame branch below must run
      // (_videoStarted is the first frame itself, so gating on it alone kept
      // that branch unreachable); once positions flow but the first frame is
      // still hidden (resume seek in flight) nothing is stalled yet.
      if (!_videoStarted && _sawProgress) return;
      if (_playbackError != null || _pendingErrorText != null) return;
      // Used to also bail out on `_engine.buffering` here — which meant a
      // stream stuck buffering forever (a dead upstream feed, or an HLS live
      // edge the player fell behind) was NEVER recovered: `playing` stays
      // true and buffering stays true, so this watchdog never even looked at
      // how long it had been that way. `playing` alone is still the right
      // gate (a user-paused stream shouldn't trip this).
      if (!_engine.playing) return;
      final last = _lastProgressAt;
      if (last == null) return;
      final stalledFor = DateTime.now().difference(last);
      final buffering = _engine.buffering;
      final isLive = widget.args.isLive;
      // Buffering forever gets a longer leash than "playing but frozen"
      // before acting — a normal rebuffer can legitimately take a few
      // seconds — but once past it, skip straight to tier 2: a pause/play
      // nudge doesn't do anything useful mid-buffer, and won't fix a
      // genuinely dead feed either. VOD gets a touch more patience than
      // live on both counts: there's no live edge to fall further behind,
      // so it's worth waiting a little longer before reopening the stream
      // (which, unlike live, means a real seek back to the resume point —
      // cheap to avoid doing twice).
      final threshold = isLive
          ? (buffering
              ? const Duration(seconds: 18)
              : const Duration(seconds: 9))
          : (buffering
              ? const Duration(seconds: 25)
              : const Duration(seconds: 15));
      if (stalledFor < threshold) return;

      // VOD's reopen must land back where playback actually stalled, same
      // reasoning (and same retrySec logic) as the "Riprova" button's own
      // onRetry — the stream genuinely dies here more often on a flaky
      // connection than an explicit error ever fires, so this is the common
      // path, not a rare fallback. Live has no resume-position concept.
      void reinitialize() {
        if (!isLive) {
          final retrySec = _lastPos > Duration.zero ? _lastPos.inSeconds : 0;
          _resumeSeek =
              ResumeSeekController(targetSec: retrySec, isLive: false);
          _reresolveCurrent(startSec: retrySec);
        } else {
          _reresolveCurrent(startSec: 0);
        }
      }

      // No first frame yet, so the clock above is only measuring "since arm":
      // a slow resolve or a cold CDN can legitimately take a while, so this
      // waits twice the buffering leash and, when it does act, goes straight
      // to the fresh URL (a pause/play nudge is meaningless before a frame
      // exists) and only once. Same reasoning as LiveStallWatchdog's own
      // pre-first-frame branch, which mobile/desktop/web share.
      if (!_sawProgress) {
        if (_stallRecoveredBeforeFirstFrame) return;
        final preFirstFrameThreshold =
            isLive ? const Duration(seconds: 36) : const Duration(seconds: 50);
        if (stalledFor < preFirstFrameThreshold) return;
        _stallRecoveredBeforeFirstFrame = true;
        perf('screen: stall watchdog — no first frame in '
            '${stalledFor.inSeconds}s → reinitializing (live=$isLive)');
        reinitialize();
        return;
      }

      if (buffering) {
        _stallStrikes = 0;
        perf('screen: stall watchdog — stuck buffering '
            '${stalledFor.inSeconds}s → reinitializing (live=$isLive)');
        reinitialize();
      } else {
        _stallStrikes++;
        perf('screen: stall watchdog — playing=true, no progress in '
            '${stalledFor.inSeconds}s (strike #$_stallStrikes, live=$isLive)');
        if (_stallStrikes <= 1) {
          _engine.pause();
          _engine.play();
        } else {
          _stallStrikes = 0;
          reinitialize();
        }
      }
      // Give the recovery attempt a full interval to show progress instead
      // of re-firing (and escalating) again 4s later while it's still
      // settling.
      _lastProgressAt = DateTime.now();
    });
  }

  /// Re-resolves what's playing now — "Riprova", the stall watchdog and
  /// "Riprendi qui". Re-resolves the *same source* ([_currentStreamId], so
  /// the same language) when known; only falls back to GetStreams + label
  /// match (the old path, which on a stream id could also trip plugins that
  /// reject GetStreams on one) when it isn't.
  void _reresolveCurrent({required int startSec, bool takeOver = false}) {
    final startPositionSec =
        resolveStartPositionSec(isLive: widget.args.isLive, seekTo: startSec);
    final stream = _currentStreamId;
    context.read<PlaybackBloc>().add(stream != null && stream.isNotEmpty
        ? SelectStreamEvent(
            pluginId: widget.args.epPluginId,
            streamId: stream,
            startPositionSec: startPositionSec,
            takeOver: takeOver)
        : InitializeVideoEvent(
            pluginId: widget.args.epPluginId,
            mediaId: _currentMediaId,
            preferredLabel: _currentSourceLabel,
            startPositionSec: startPositionSec,
            takeOver: takeOver));
  }

  // ── Manual "restart in place" (TV freeze fallback) ──────────────────────
  //
  // The stall watchdog above only ever sees a genuinely stuck *position* —
  // it can't detect the other freeze reported on some Android TV boxes
  // (Amlogic in particular): the decoder gets wedged against a dead render
  // Surface after a mid-stream reconfigure (an ABR switch or an HLS
  // discontinuity — either can be triggered by the same kind of network
  // blip), while audio and the position clock keep advancing normally.
  // better_player_plus creates that
  // Surface once per native player instance and never reattaches it, so even
  // a full `_engine.open()` reopen (same instance) can't recover it — only
  // tearing the whole PlayerEngine down and building a fresh one does (which
  // is what exiting and re-entering the screen already did by accident).
  // This exposes the same recovery from the live overlay's restart button,
  // without losing the screen/overlay state.
  //
  // No automatic trigger: unlike the position stall above, there is no
  // Dart-observable signal that the picture is frozen while everything else
  // (audio, position, playing) reports healthy — the underlying frame-render
  // count isn't exposed past the plugin's Dart API. Manual only.
  // Automatic trigger for the restart below. The patched better_player_plus
  // detects the frozen picture natively (no new frames while the position
  // keeps advancing), tries a surface re-attach first, and only reports here
  // when that didn't help. Budgeted so a box that freezes on every stream
  // doesn't restart forever — past it the manual button is still there.
  final List<DateTime> _autoRestarts = [];

  // _restartPlayerInPlace() awaits fresh.initialize() before it swaps
  // _engine, so an overlapping second call (a second tap on the overlay's
  // «Riavvia», or one while the auto-restart above is awaiting) would build
  // a second engine and leave the first one orphaned — never assigned to
  // _engine, never opened, never disposed, i.e. a native decoder held for
  // the life of the process. Both entry points are unguarded (the button's
  // onPressed is bare), so the overlap is stopped here instead.
  bool _restartingPlayer = false;

  void _onVideoFrozen() {
    // Same "is this stream really ours to recover" gates as the stall
    // watchdog: not mid episode-switch (_lastStreamUrl may still be the
    // outgoing episode), not under an error overlay, not taken over.
    if (!mounted ||
        _transitioningEpisode ||
        _takeoverPrompt != null ||
        _playbackError != null ||
        _pendingErrorText != null) {
      return;
    }
    final now = DateTime.now();
    _autoRestarts
        .removeWhere((t) => now.difference(t) > kVideoFrozenRestartWindow);
    if (_autoRestarts.length >= kVideoFrozenRestartBudget) {
      perf('screen: video frozen — auto-restart budget used up, manual only');
      return;
    }
    _autoRestarts.add(now);
    perf('screen: video frozen — restarting player in place '
        '(#${_autoRestarts.length})');
    _restartPlayerInPlace();
  }

  Future<void> _restartPlayerInPlace() async {
    if (_restartingPlayer) return; // one restart in flight — see the flag
    final url = _lastStreamUrl;
    if (url == null) return; // nothing resolved yet — nothing to reopen
    // VOD picks up where playback actually was (the button used to be
    // live-only; the frozen-video auto-restart reaches here for VOD too).
    // Captured before the old engine goes away.
    final resumeAt = !widget.args.isLive && _lastEnginePos > Duration.zero
        ? _lastEnginePos
        : null;
    perf('screen: manual player restart in place');
    _stallStrikes = 0;
    _errorGrace.cancel();
    _autoRetry.cancel();
    setState(() {
      _playbackError = null;
      _pendingErrorText = null;
      _videoStarted = false;
    });
    _restartingPlayer = true;
    try {
      // Detach the old engine's callbacks before it's torn down, but don't
      // dispose it yet — `_engine` must keep pointing at a live, still-usable
      // instance (buildView() et al.) for as long as `await` below can yield
      // to a rebuild.
      final old = _engine;
      old.onError = null;
      old.onVideoFrozen = null;
      old.removeListener(_onEngineChanged);

      final fresh = PlayerEngine.create();
      // The user's speed choice survives the restart (re-applied on open).
      unawaited(fresh.setSpeed(old.speed));
      fresh.onError = _onEngineError;
      fresh.onVideoFrozen = _onVideoFrozen;
      fresh.addListener(_onEngineChanged);
      await fresh.initialize(
        PlayerSubtitleStyle(
          fontSize: _subtitleFontSize,
          color: _subtitleColor,
          backgroundEnabled: _subtitleBgEnabled,
          bottomPadding: _subtitleBottomPadding,
        ),
        isLive: widget.args.isLive,
        bufferSeconds: _bufferSec,
      );
      if (!mounted) {
        // The screen itself got torn down while we were awaiting — its own
        // dispose() already released `old` (still `_engine` at that point);
        // `fresh` was never wired in, so it's the only thing left to clean up.
        fresh.dispose();
        return;
      }
      setState(() => _engine = fresh);
      if (_muted) fresh.setVolume(0);
      old.dispose();
      // resumeAt is where this stream actually was when it froze — never
      // _resumeSeek's original Continue-Watching target, which would rewind
      // past it. Live has none.
      _engine.open(url,
          headers: _lastStreamHeaders,
          startPosition: resumeAt,
          format: _lastStreamFormat);
    } finally {
      _restartingPlayer = false;
    }
  }

  // One-shot: backfill the series name / synopsis / parent id when a launch
  // path didn't pass them, so _saveProgress stores a complete
  // continue-watching entry (overline + hero logo/plot lookup later).
  Future<void> _resolveSeriesMetaIfMissing() async {
    if (widget.args.isLive) return;
    if (_showTitle.isNotEmpty &&
        _plot.isNotEmpty &&
        _parentId.isNotEmpty &&
        _genres.isNotEmpty) {
      return;
    }
    try {
      final repo = getIt<MediaRepository>();
      // No parent id in the args → read it off the current media's own
      // details (episodes carry show_id). A standalone movie has no parent;
      // its own plot is the one to keep.
      if (_parentId.isEmpty) {
        final self =
            await repo.getDetails(widget.args.epPluginId, _currentMediaId);
        if (!mounted) return;
        _parentId = self.item.showId;
        if (self.hasMovie()) {
          final m = self.movie;
          if (_plot.isEmpty) _plot = m.plot;
          if (_genres.isEmpty) _genres = m.genres;
          if (_year == 0 && m.year > 0) _year = m.year;
        }
        if (_rating == 0 && self.item.rating > 0) _rating = self.item.rating;
        if (_year == 0 && self.item.year > 0) _year = self.item.year;
      }
      if (_parentId.isEmpty) return;
      final res = await repo.getDetails(widget.args.epPluginId, _parentId);
      if (!mounted) return;
      if (_showTitle.isEmpty && res.item.title.isNotEmpty) {
        _showTitle = res.item.title;
      }
      if (_rating == 0 && res.item.rating > 0) _rating = res.item.rating;
      if (_year == 0 && res.item.year > 0) _year = res.item.year;
      if (res.hasSeries()) {
        final s = res.series;
        if (_plot.isEmpty && s.plot.isNotEmpty) _plot = s.plot;
        if (_genres.isEmpty && s.genres.isNotEmpty) _genres = s.genres;
        if (_year == 0 && s.year > 0) _year = s.year;
      }
    } catch (_) {
      // ignore — card falls back to the episode title / no plot
    }
  }

  // One-shot: rebuild the prev/next-episode list when a launch path didn't
  // pass one (continue-watching taps carry only the single episode). Runs in
  // the background after playback has already started — the buttons just
  // appear a beat later. `_currentMediaId` here is the resolved stream id,
  // not a bare episode id, so matches fall back to the episode title.
  Future<void> _resolveEpisodeListIfMissing() async {
    if (widget.args.isLive ||
        _currentEpisodeList.isNotEmpty ||
        _parentId.isEmpty) {
      return;
    }
    final target = episodeMatchKey(_currentTitle);
    try {
      final eps = await resolvePlaybackEpisodes(getIt<MediaRepository>(),
          pluginId: widget.args.epPluginId,
          parentId: _parentId,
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
      // ignore — no prev/next this session
    }
  }

  // One-shot: the season list a crossing needs when the launch didn't carry
  // one (a Continue Watching resume knows only the episode and its parent —
  // see continue_watching_launch.dart). Without it the rebuilt list is the
  // only thing the player knows and the series stops dead at its last
  // episode: no "Prossimo episodio", and a crossing that is requested anyway
  // (auto-advance, the outro button) finds no adjacent season.
  Future<void> _resolveSeasonsIfMissing() async {
    if (widget.args.isLive || _allSeasonIds.isNotEmpty || _parentId.isEmpty) {
      return;
    }
    try {
      final res = await getIt<MediaRepository>()
          .getDetails(widget.args.epPluginId, _parentId);
      final seasons = seasonsOfDetails(res,
          currentSeasonNumber:
              numberForEpisode(_currentSeasonNumbers, _currentEpisodeIndex));
      if (!mounted || seasons == null) return;
      setState(() {
        _allSeasonIds = seasons.ids;
        _allSeasonLabels = seasons.labels;
        _currentSeasonIndex = seasons.seasonIndex;
      });
    } catch (_) {
      // ignore — no season crossing this session
    }
  }

  void _applyResolvedEpisodes(List<PlaybackEpisode> eps, String target) {
    if (!mounted) return;
    final idx =
        matchPlaybackEpisode(eps, currentId: _currentMediaId, target: target);
    if (idx < 0) return;
    setState(() {
      _currentEpisodeList = [for (final e in eps) e.id];
      _currentEpisodeTitles = [for (final e in eps) e.title];
      _currentEpisodeThumbs = [for (final e in eps) e.thumb];
      _currentEpisodeNumbers = [for (final e in eps) e.episodeNumber];
      _currentSeasonNumbers = [for (final e in eps) e.seasonNumber];
      _currentEpisodeIndex = idx;
    });
    _inferSourceLabelIfMissing(eps[idx].id);
    // The settings were already open: "Lingua" can be asked for only now.
    if (_uiCubit.state.settingsOpen) unawaited(_loadLanguages());
  }

  /// A Continue Watching launch carries the stream id but not its source
  /// label — without it the next episode resolved with whatever source came
  /// first (often another language). Recovered once from this episode's own
  /// sources; see source_continuity.dart.
  Future<void> _inferSourceLabelIfMissing(String episodeId) async {
    final stream = _currentStreamId;
    if (_currentSourceLabel.isNotEmpty || stream == null) return;
    final label = await inferSourceLabel(getIt<MediaRepository>(),
        pluginId: widget.args.epPluginId,
        episodeId: episodeId,
        streamId: stream);
    if (!mounted || label == null || _currentSourceLabel.isNotEmpty) return;
    if (_currentStreamId != stream) return; // moved on meanwhile
    _currentSourceLabel = label;
  }

  @override
  void dispose() {
    RemoteReceiver.instance.detachPlayer(_remote);
    _stillWatching.detach();
    _mediaSession.clear();
    perf('screen: dispose (videoStarted=$_videoStarted)');
    _backgroundReleaseTimer?.cancel();
    _errorGrace.cancel();
    _autoRetry.cancel();
    _stallWatchdog?.cancel();
    _optimisticSeekClearTimer?.cancel();
    _remoteSeekCommit?.cancel();
    _resumeCoverSafetyTimer?.cancel();
    AppLifecycleReactor.instance.state.removeListener(_onAppLifecycle);
    _engine.removeListener(_onEngineChanged);
    _uiCubit.close(); // cancella internamente il suo _hideTimer
    _heartbeat.close(); // final save
    final viewModeToken = _viewModeToken;
    if (viewModeToken != null) contentViewModes.close(viewModeToken);
    // Drop the prefetch still in flight: its getStreams → resolveStream →
    // getDetails chain runs up to ~50s and would keep resolving for a player
    // that is about to release this device's lease.
    _prefetcher.clear();
    // Best-effort, never blocks teardown — catches any exit path that
    // doesn't go through _exitPlayer (e.g. a profile switch/logout popping
    // the whole nav stack while the player is open). Harmless to call twice
    // if _exitPlayer already did (idempotent server-side).
    getIt<MediaRepository>().releasePlayback();
    WakelockPlus.disable();
    _engine.dispose();
    getIt<PluginBloc>().resumePolling();
    super.dispose();
  }

  // Mirrors mobile/desktop/web's own lifecycle handler — see its call site
  // in initState for why TV never had this until now. The engine's own
  // native decoder already pauses when backgrounded; this only gates the
  // 15s heartbeat and forces one last save the instant the app can no
  // longer be seen, same reasoning as the other 3 platforms.
  void _onAppLifecycle() {
    if (!mounted) return;
    if (AppLifecycleReactor.instance.isBackgrounded) {
      _heartbeat.setBackgrounded(true);
      // TV-only (contract "One device playing per profile"): the heartbeat
      // above just stopped, so nothing keeps renewing this device's lease
      // while backgrounded — it would lapse by itself in ~90s anyway. A
      // *brief* trip to the launcher (checking a notification, switching
      // inputs for a second) shouldn't give up the lease — only a real
      // "actually done with this device for now" background does, which is
      // what this longer, separate timer is for. Cancelled below the moment
      // the app is foregrounded again before it fires.
      _backgroundReleaseTimer?.cancel();
      _backgroundReleaseTimer = Timer(kBackgroundReleaseTimeout, () {
        getIt<MediaRepository>().releasePlayback();
      });
    } else {
      _backgroundReleaseTimer?.cancel();
      _backgroundReleaseTimer = null;
      _heartbeat.setBackgrounded(false);
    }
  }

  // ── Progress ───────────────────────────────────────────────────────────────

  Future<void> _saveProgress() async {
    // Once the end-of-title handling has cleared the continue-watching entry
    // (≥95% watched, or rolled forward), the tracker ignores every remaining
    // caller of this method — the stream.playing listener firing on natural
    // EOF, the 15s heartbeat, and the unconditional dispose() save.
    // _transitioningEpisode: see its doc comment — mid episode-switch there's
    // nothing reliable to save (the one call that must go through
    // regardless, the final save for the outgoing episode fired from
    // _resolveEpisodeAt, runs before this flag is set, so it's unaffected).
    if (_transitioningEpisode) return;
    await _cw.save(position: _engine.position, duration: _engine.duration);
  }

  /// Writes a continue-watching row the instant the stream opens, even at
  /// position 0 for a title with no resume point yet — mycelium no longer
  /// gates Continue Watching on a minimum position, so a title should
  /// appear there as soon as it's opened rather than waiting for the first
  /// 15s heartbeat.
  ///
  /// Deliberately NOT `_engine.position`: this runs synchronously right
  /// after `_engine.open()`, before the engine has decoded a single frame
  /// — the getter still reads 0 at this point even when opening a title
  /// that already has real Continue Watching progress, and
  /// ResumeSeekController's own seek only lands a tick or more later. That
  /// used to send `position: 0` straight to mycelium the instant *every*
  /// resume was opened, not just a fresh one — harmless if playback then
  /// continues (later heartbeats/`_onPosition` overwrite it with the real,
  /// advancing position), but if the user backs out while the stream is
  /// still loading/buffering (before any of those land), that 0 is the
  /// last thing saved: the CW entry is zeroed for a title the user never
  /// actually rewound. `_resumeSeek.targetSec` is the position this same
  /// open() call already asked the engine to resume at — known
  /// synchronously, no race — so this now reports *that* (still 0 for a
  /// title with nothing to resume) instead of guessing from an engine that
  /// hasn't caught up yet.
  Future<void> _markOpened() => _cw.markStarted(
        position: Duration(seconds: _resumeSeek.targetSec),
        duration: _engine.duration,
      );

  /// Feeds the ids Continue Watching is about to store for this title (the
  /// stream id once resolved, the series id once looked up) to the
  /// per-content "Formato" memory, so it still recognises the title when it
  /// is reopened from Continue Watching.
  void _trackViewMode() {
    final t = _viewModeToken;
    if (t == null) return;
    contentViewModes
        .track(t, parentId: _parentId, ids: [_cwId, _currentMediaId]);
  }

  /// What Continue Watching stores for the item playing right now — read
  /// from the live episode/season fields, which change mid-session.
  CwSnapshot _cwSnapshot() => CwSnapshot(
        pluginId: widget.args.epPluginId,
        cwId: _cwId,
        parentId: _parentId,
        // Card main line = what you're watching now ("Episodio 5" for an
        // episode, the film title for a movie); the series name rides in
        // showTitle and the card shows it as a small overline above it.
        title: _currentTitle ?? '',
        showTitle: _showTitle,
        poster: _currentEpisodePoster(),
        rating: _rating,
        genres: _genres,
        plot: _plot,
        year: _year,
        episodeList: _currentEpisodeList,
        episodeIndex: _currentEpisodeIndex,
        episodeTitles: _currentEpisodeTitles,
        episodeThumbs: _currentEpisodeThumbs,
        seasonNumbers: _currentSeasonNumbers,
        episodeNumbers: _currentEpisodeNumbers,
        knownSeasonIds: _allSeasonIds,
        sourceLabel: _currentSourceLabel,
        seriesPoster: widget.args.seriesPoster,
        seriesCoverUrl: widget.args.seriesCoverUrl,
        fallbackPoster: widget.args.poster,
      );

  /// The episode line the TV overlay shows under the title: this episode's
  /// own numbering, formatted like everywhere else in the app
  /// (episode_poster.dart's episodeBadge). `_currentEpisodeIndex` is only a
  /// position in the list — a series served in blocks of 100 has its 350th
  /// episode at index 49, and a season can start at a special — so the
  /// overlay must not label it as the episode number. Empty when the plugin
  /// never tagged the episode: the overlay then falls back to the position.
  String _overlayEpisodeLabel() {
    final number =
        numberForEpisode(_currentEpisodeNumbers, _currentEpisodeIndex);
    if (number <= 0) return '';
    return episodeBadge(
        numberForEpisode(_currentSeasonNumbers, _currentEpisodeIndex), number,
        numbering:
            EpisodeNumberings.of(widget.args.epPluginId, widget.args.parentId));
  }

  /// This episode's Continue Watching cover — its own thumbnail if we have
  /// one, the series poster otherwise, `widget.args.poster` (the entry
  /// point's own cover) as a last resort. See episode_poster.dart's doc
  /// comment for the bug this replaces (the cover used to stay stuck on
  /// whichever episode the session started on, for the whole session).
  String _currentEpisodePoster() => posterForEpisode(
        episodeThumbs: _currentEpisodeThumbs,
        index: _currentEpisodeIndex,
        seriesCoverUrl: widget.args.seriesCoverUrl,
        seriesPoster: widget.args.seriesPoster,
        fallback: widget.args.poster,
      );

  // ── Resume-from-timestamp ─────────────────────────────────────────────────
  //
  // No "fire immediately at open()" hack here anymore (there used to be
  // one, _issueResumeSeek, with a dummy Duration.zero) — PlayerEngine.open's
  // own startPosition (see _startPlayback) is now what gets there "as early
  // as possible"; ResumeSeekController.onPosition's first real call (from
  // the first genuine position tick, below) either confirms that already
  // landed or falls back to seeking, per its own doc.

  void _maybeResumeSeek(Duration pos) {
    // Not the last ticks of the version being left: already past the target,
    // they passed for the resume landed, and the new one opened from 0.
    if (!_playbackReady) return;
    _resumeSeek.onPosition(pos, _engine.seek);
  }

  // ── Position listener ──────────────────────────────────────────────────────

  void _onPosition(Duration pos) {
    _lastProgressAt = DateTime.now();
    _sawProgress = true;
    _liveFailover?.playing();
    // Real forward progress — whatever the stall watchdog was escalating
    // toward, drop it back to the first (gentlest) tier.
    _stallStrikes = 0;
    // Position updates only arrive while the player is actively decoding — a
    // stream that's still advancing has recovered from whatever transient
    // error triggered _playbackError, even mid-playback (not just on the
    // very first frame; see _onPlayingChanged for the same reasoning).
    if (mounted && (_playbackError != null || _pendingErrorText != null)) {
      _errorGrace.cancel();
      _pendingErrorText = null;
      if (_playbackError != null) setState(() => _playbackError = null);
    }
    if (!mounted) return;

    // Resume-from-timestamp must run before the "Primo frame" check below so
    // _resumeSeek.isDone reflects this tick's own landed/confirmed state
    // (not last tick's) — see ResumeSeekController.onPosition's doc: the
    // very first call here either confirms the engine already opened at the
    // target (PlayerEngine.open's own startPosition) or issues the
    // fallback seek, and either way _videoStarted below must wait for it.
    _maybeResumeSeek(pos);
    // Not the ticks from 0 of a stream still on its way to the resume point.
    if (_resumeSeek.isDone && pos > Duration.zero && !_transitioningEpisode) {
      _lastPos = pos;
      if (_interrupted && _videoStarted && _engine.playing) {
        _autoRetry.progressed(pos);
        if (!_autoRetry.started) _interrupted = false;
      }
    }

    // Primo frame — gated on the resume seek being done (confirmed landed,
    // or never applicable) too, not just "some position arrived": without
    // this, the very first tick after open() (often still ~0 while the
    // resume seek is in flight) would flip this immediately, revealing frame
    // 0 for an instant before _maybeResumeSeek's own seek jumps forward —
    // exactly the flash this was meant to hide. _resumeCoverSafetyTimer is
    // the backstop if the resume seek itself never lands.
    if (mounted &&
        _playbackReady &&
        !_videoStarted &&
        pos.inMilliseconds > 0 &&
        _resumeSeek.isDone) {
      perf('screen: ***** FIRST FRAME VISIBLE ***** (videoStarted)');
      _resumeCoverSafetyTimer?.cancel();
      Metrics.playFirstFrame();
      SourceMemory.remember(
          widget.args.epPluginId, widget.args.parentId, _currentSourceLabel);
      _videoStartedOnce = true;
      setState(() => _videoStarted = true);
      _uiCubit.onVideoStarted();
      // The overlay is visible from the start (PlayerUiState.overlayVisible
      // defaults true), but nothing had ever given its play/pause button
      // real Flutter focus — the *only* other place that does
      // (_onKey's arrow-key handler) only fires on a hidden→shown
      // transition, which never happens on this very first frame. Without
      // this, arrow keys at playback start are consumed by the screen-level
      // Focus as raw seek shortcuts instead of visibly moving focus onto
      // any control.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.args.isLive) {
          _liveOverlayKey.currentState?.requestInitialFocus();
        } else {
          _overlayKey.currentState?.requestInitialFocus();
        }
      });
    }

    // Skip markers: compute the currently-active interval
    final posF = pos.inMilliseconds / 1000.0;
    SkipInterval? active;
    for (final interval in _skipIntervals) {
      if (posF >= interval.start && posF < interval.end - 1) {
        active = interval;
        break;
      }
    }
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
      final appeared = active != null && _activeSkip == null;
      setState(() {
        if (active != null && active != _activeSkip) _skipDismissed = false;
        _activeSkip = active;
        _skipLeft = auto.left;
      });
      if (appeared) {
        _focusPrompt();
      }
    }

    // Next episode countdown: the ending and the last seconds (nextEpisodeTick)
    if (!widget.args.isLive && _videoStarted) {
      final dur = _engine.duration;
      final hasNext = _hasNextEpisode;
      // Warm the next episode once we're most of the way through this one —
      // same-season only, same kPrefetchThreshold as the other 3 platforms
      // (episode_prefetch.dart).
      _prefetcher.maybeStartInSeason(
        position: pos,
        duration: dur,
        episodeList: _currentEpisodeList,
        episodeTitles: _currentEpisodeTitles,
        episodeIndex: _currentEpisodeIndex,
        currentSourceLabel: _currentSourceLabel,
      );
      if (hasNext && dur.inSeconds > kMinDurationForEndOfEpisodeLogicSec) {
        var tick = nextEpisodeTick(
            position: pos,
            duration: dur,
            skips: _skipIntervals,
            dismissed: _nextEpisodeDismissed,
            nextSec: _autoplay.nextEpisodeSec);
        final atEnd = _autoplay.arrivedAtEnd(tick);
        if (atEnd) {
          // «Mai da solo»: the last picture stays, with the way to go on,
          // back if it had been closed.
          _nextEpisodeDismissed = false;
          _engine.pause();
          tick = const NextEpisodeTick(bannerSecs: kNextEpisodeNever);
        }
        if (tick.bannerSecs != null) {
          final wasShown = _uiCubit.state.nextEpisodeSecs != null;
          _uiCubit.setNextEpisodeSecs(tick.bannerSecs);
          if (!wasShown || atEnd) {
            _focusPrompt(evenFromBar: atEnd);
          }
        } else {
          _uiCubit.setNextEpisodeSecs(null);
        }
        if (tick.advance && !_autoAdvanced) {
          _autoAdvanced = true;
          if (_stillWatching.shouldAsk) {
            _askStillWatching();
          } else {
            _stillWatching.noteAutoAdvance();
            _goToEpisode(_currentEpisodeIndex + 1);
          }
        }
      }
      // End-of-title continue-watching handling. Three cases:
      //
      //  - Episode with a NEXT episode in this same season, ~90% in: roll
      //    the CW entry forward to that next episode (barely-started, so it
      //    shows as "up next" with an empty progress bar) and drop the
      //    current one. Without this, finishing an episode and leaving
      //    before the last-30s auto-advance wiped the whole series out of
      //    Continue Watching — you'd have to go dig the series back up and
      //    find your place.
      //  - Last episode of a season (or a download played with no list),
      //    ~95% in: the entry moves to the next season's first episode
      //    (cw_advance.dart), or goes when the series is over.
      //  - Movie, ~95% in: it really is finished — drop it so it doesn't
      //    linger at ~100% forever.
      // _transitioningEpisode: mid episode-switch, `pos`/`dur` here can still
      // be the outgoing episode's while `_currentMediaId`/`_currentEpisodeIndex`
      // already point at the incoming one (or vice versa, right as the new
      // stream attaches) — same failure mode as the other 3 platforms'
      // equivalent guard.
      // (ContinueWatchingTracker.maybeClear, shared with the other 3.)
      if (!_transitioningEpisode) {
        _cw.maybeClear(
            position: pos, duration: dur, prefetched: _prefetcher.cached);
      }
    }
  }

  // ── Playback start ─────────────────────────────────────────────────────────

  // Actually spins up the native player (BetterPlayerController on Android →
  // a real Surface/SurfaceTexture allocated by the plugin, or the mpv/media_kit
  // player on desktop/web) the first time it's needed, right before the
  // resolved URL is handed to it.
  //
  // Used to happen unconditionally in initState, i.e. the instant this
  // screen opened — before the plugin has even started resolving the
  // stream (which for some live sources can mean several seconds of
  // server-side work, narrated by the progress messages in the UI). On the
  // weak Amlogic TV boxes this
  // screen also targets (Tanix W2 / S905W, Mali-450 — same class of
  // hardware behind the ImpellerBackend/EnableSurfaceControl workarounds in
  // AndroidManifest.xml), a hard whole-screen compositor freeze has been
  // reported reliably during exactly that resolve window — i.e. while a
  // Surface nobody needs yet (the screen is fully covered by an opaque
  // black cover until the first frame regardless, see the Stack in build())
  // sat allocated and idle, stretching a fragile moment that AndroidManifest
  // already documents as freeze-prone from a handful of frames to several
  // seconds on every single live open. Narrowing the window back to "right
  // before a real frame is imminent" costs nothing —
  // buildView() already renders SizedBox.shrink() until this has run — and
  // doesn't reopen the older bug the always-painted RepaintBoundary above
  // this was protecting against (a live stream's own first-frame wait,
  // which only starts after this runs, not before it).
  void _ensureEngineInitialized() {
    if (_engineInitialized) return;
    _engineInitialized = true;
    _engine.initialize(
      PlayerSubtitleStyle(
        fontSize: _subtitleFontSize,
        color: _subtitleColor,
        backgroundEnabled: _subtitleBgEnabled,
        bottomPadding: _subtitleBottomPadding,
      ),
      isLive: widget.args.isLive,
      bufferSeconds: _bufferSec,
    );
    perf('screen: engine initialized (${_engine.runtimeType})');
  }

  void _updateMediaSession() {
    final episodic = !widget.args.isLive && _currentEpisodeList.isNotEmpty;
    _mediaSession.update(
      title: _currentTitle ?? widget.args.showTitle,
      subtitle: (_currentTitle ?? '').isNotEmpty ? widget.args.subtitle : '',
      artworkUrl: _currentEpisodePoster(),
      onPlay: _play,
      // No pause on a live (the remote's pause key is ignored too). A no-op,
      // not null: without a handler the browser pauses the <video> itself.
      onPause: widget.args.isLive ? () {} : _engine.pause,
      onSeekBy: widget.args.isLive
          ? null
          : (s) => _engine.seek(_engine.position + Duration(seconds: s)),
      onNext: episodic && !_resolvingEpisode
          ? () => _goToEpisode(_currentEpisodeIndex + 1)
          : null,
      onPrevious: episodic && !_resolvingEpisode && _currentEpisodeIndex > 0
          ? () => _goToEpisode(_currentEpisodeIndex - 1)
          : null,
    );
  }

  void _startPlayback(
      String url, Map<String, String> headers, Map<String, String> extra,
      {StreamFormat format = StreamFormat.auto}) {
    if (widget.args.isAudio) format = format.forAudio(url);
    _ensureEngineInitialized();
    _updateMediaSession();
    List<SkipInterval> intervals = const [];
    final skipJson = extra['skip_times'];
    if (skipJson != null && skipJson.isNotEmpty) {
      try {
        final list = jsonDecode(skipJson) as List;
        intervals = list
            .map((r) {
              final interval = r['interval'] as Map<String, dynamic>;
              final typeStr = (r['skipType'] as String?) ?? '';
              final type = switch (typeStr) {
                'op' => SkipType.op,
                'ed' => SkipType.ed,
                'recap' => SkipType.recap,
                _ => null,
              };
              if (type == null) return null;
              return SkipInterval(
                type: type,
                start: (interval['startTime'] as num).toDouble(),
                end: (interval['endTime'] as num).toDouble(),
              );
            })
            .whereType<SkipInterval>()
            .toList();
      } catch (e) {
        if (kDebugMode) debugPrint('[skip] parse error: $e');
      }
    }
    // A grace timer armed by a previous stream's transient buffering error
    // can still be pending here — without cancelling it, it fires 8s later
    // against *this* new stream and shows the old error message over one
    // that's actually loading fine.
    _errorGrace.cancel();
    _audioPref.reset();
    _forcedSubs.reset();
    _lastStreamUrl = url;
    _lastStreamHeaders = headers;
    _lastStreamFormat = format;
    setState(() {
      _playbackReady = true;
      _videoStarted = false;
      _skipIntervals = intervals;
      _activeSkip = null;
      _skipDismissed = false;
      _skipLeft = null;
      _autoAdvanced = false;
      _nextEpisodeDismissed = false;
      _playbackError = null;
    });
    perf('screen: engine.open()  host=${Uri.tryParse(url)?.host ?? '?'}'
        '  headers=${headers.length}');
    _engine.open(url,
        headers: headers,
        startPosition: _resumeSeek.pendingStartPosition,
        format: format);
    if (!widget.args.isLive) _markOpened();
    // Backstop for the "Primo frame" gate in _onPosition: if the resume
    // seek/confirmation never lands (dropped seek, no more position ticks),
    // don't leave the cover up forever — reveal the video anyway after a
    // few seconds. Cancelled (and re-armed) on every open(), and cancelled
    // early in _onPosition the moment _videoStarted actually flips on its
    // own.
    _resumeCoverSafetyTimer?.cancel();
    _resumeCoverSafetyTimer = Timer(kResumeCoverSafetyTimeout, () {
      if (mounted && !_videoStarted) setState(() => _videoStarted = true);
    });
    // The new stream is confirmed resolved and opening — whatever transition
    // _resolveEpisodeAt started (if any; a no-op when this is the very first
    // stream) is over, heartbeat/dispose saves are safe again.
    _transitioningEpisode = false;
  }

  // ── Episode navigation ─────────────────────────────────────────────────────

  bool get _hasNextEpisode =>
      _currentEpisodeIndex < _currentEpisodeList.length - 1 ||
      (_currentSeasonIndex < _allSeasonIds.length - 1 &&
          _allSeasonIds.isNotEmpty);

  // ── Remote control (remote_receiver.dart) ────────────────────────────
  late final _remote =
      RemotePlayerControl(state: _remoteState, handle: _remoteCommand);
  String _remoteSig = '';

  bool get _remoteHasPrev =>
      !widget.args.isLive &&
      (_currentEpisodeIndex > 0 ||
          (_currentSeasonIndex > 0 && _allSeasonIds.isNotEmpty));

  bool get _remoteHasNext =>
      !widget.args.isLive &&
      _currentEpisodeIndex >= 0 &&
      (_currentEpisodeIndex < _currentEpisodeList.length - 1 ||
          (_currentSeasonIndex < _allSeasonIds.length - 1 &&
              _allSeasonIds.isNotEmpty));

  // The skip prompt as the screen shows it (see the Skip button in build).
  bool get _remoteSkipShown =>
      _activeSkip != null &&
      !_skipDismissed &&
      _videoStarted &&
      !(_activeSkip!.type == SkipType.ed &&
          _uiCubit.state.nextEpisodeSecs != null) &&
      // «Subito» is about to skip it: no button for a moment.
      !(_engine.playing &&
          _autoplay.skip.skipsAtOnce(_activeSkip!, _autoplay.skipIntroSec));

  bool get _remoteOutroToNext =>
      _activeSkip?.type == SkipType.ed && _hasNextEpisode && !_resolvingEpisode;

  String get _remoteSkipLabel => !_remoteSkipShown
      ? ''
      : _remoteOutroToNext
          ? 'Prossimo episodio'
          : _activeSkip!.label;

  void _remoteSkip() {
    if (_remoteSkipShown) _skipNow();
  }

  bool get _promptUp =>
      _remoteSkipShown || _uiCubit.state.nextEpisodeSecs != null;

  /// Focus on the skip button or the next-episode banner, pushed once it is
  /// mounted: with the controls holding focus its own autofocus is a no-op.
  /// Not off the seek bar while the controls are up: whoever is moving along
  /// it lost the presses after the one that entered the opening.
  void _focusPrompt({bool evenFromBar = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!evenFromBar &&
          _uiCubit.state.overlayVisible &&
          (_overlayKey.currentState?.seekBarFocused ?? false)) {
        return;
      }
      final banner = _nextEpisodeKey.currentState;
      banner != null
          ? banner.requestInitialFocus()
          : _skipIntroKey.currentState?.requestInitialFocus();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Off the prompt, back to the seek bar right under it. The overlay first:
  /// the bar is inside ExcludeFocus while hidden, so a bare requestFocus
  /// would land nowhere.
  void _promptToBar() {
    _uiCubit.showOverlay();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _overlayKey.currentState?.focusSeekBar();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The skip button's OK, here or on the phone.
  void _skipNow() {
    final skip = _activeSkip;
    if (skip == null) return;
    final toNext = _remoteOutroToNext;
    _dismissSkip();
    if (toNext) {
      _goToEpisode(_currentEpisodeIndex + 1);
    } else {
      _engine.seek(Duration(milliseconds: (skip.end * 1000).toInt()));
    }
  }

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
    if (_skipLeft == null || skip == null || !_remoteSkipShown) return false;
    _autoplay.skip.settle(skip);
    setState(() => _skipLeft = null);
    return true;
  }

  // The count follows a video that is really playing where it should: not
  // before the resume point is reached, nor under a prompt or a held ←/→.
  bool _autoSkipRuns(Duration pos) =>
      pos > Duration.zero &&
      _videoStarted &&
      _resumeSeek.isDone &&
      !_transitioningEpisode &&
      !_resolvingEpisode &&
      !_remoteSeek.active &&
      _playbackError == null &&
      _takeoverPrompt == null &&
      _engine.playing &&
      !_engine.buffering;

  // Play on an episode held at its end («Mai da solo») goes on to the next
  // one: the engine would start it over.
  bool _playNextFromEnd() {
    if (_engine.playing ||
        !_hasNextEpisode ||
        !_autoplay.heldAtEnd(_engine.position, _engine.duration)) {
      return false;
    }
    _goToEpisode(_currentEpisodeIndex + 1);
    return true;
  }

  void _play() {
    if (!_playNextFromEnd()) _engine.play();
  }

  void _playOrPause() {
    if (!_playNextFromEnd()) _engine.playOrPause();
  }

  /// Tells the phone about a change it shows (not every position tick).
  void _remoteMaybeChanged() {
    final sig =
        '$_remoteSkipLabel|${_engine.playing}|${_engine.buffering}|$_videoStarted|'
        '$_currentEpisodeIndex|$_muted|${_engine.activeAudioTrack?.id}|'
        '${_engine.activeSubtitleTrack?.id}|$_playbackError';
    if (sig == _remoteSig) return;
    _remoteSig = sig;
    RemoteReceiver.instance.changed();
  }

  RemotePlayerState _remoteState() {
    final s = _cwSnapshot();
    final RemotePlayerState_Phase phase;
    if (_playbackError != null) {
      phase = RemotePlayerState_Phase.ERROR;
    } else if (!_videoStarted || _resolvingEpisode) {
      phase = RemotePlayerState_Phase.LOADING;
    } else if (_engine.buffering) {
      phase = RemotePlayerState_Phase.BUFFERING;
    } else {
      phase = _engine.playing
          ? RemotePlayerState_Phase.PLAYING
          : RemotePlayerState_Phase.PAUSED;
    }
    final subs = _engine.subtitleTracks.where((t) => !t.isOff);
    return RemotePlayerState(
      phase: phase,
      pluginId: s.pluginId,
      mediaId: s.cwId,
      parentId: s.parentId,
      title: _currentTitle ?? '',
      showTitle: _showTitle,
      poster: s.poster,
      backdrop: _remoteBackdrop(),
      seasonNumber: s.seasonNumber,
      episodeNumber: s.episodeNumber,
      episodeNumbering: EpisodeNumberings.of(s.pluginId, s.parentId),
      position: _engine.position.inMilliseconds / 1000,
      duration: widget.args.isLive ? 0 : _engine.duration.inMilliseconds / 1000,
      live: widget.args.isLive,
      muted: _muted,
      audio: [
        for (final t in _engine.audioTracks)
          RemoteTrack(id: t.id, label: t.label)
      ],
      subtitles: [for (final t in subs) RemoteTrack(id: t.id, label: t.label)],
      audioId: _engine.activeAudioTrack?.id ?? '',
      subtitleId: _engine.activeSubtitleTrack?.isOff == true
          ? ''
          : _engine.activeSubtitleTrack?.id ?? '',
      hasNext: _remoteHasNext,
      hasPrev: _remoteHasPrev,
      error: _playbackError ?? '',
      skipLabel: _remoteSkipLabel,
    );
  }

  /// The phone remote's landscape image: this episode's still, else the
  /// title's backdrop, else the series' horizontal cover; "" = none (the
  /// phone uses the poster).
  String _remoteBackdrop() {
    final i = _currentEpisodeIndex;
    final thumbs = _currentEpisodeThumbs;
    return remoteBackdrop(
      episodeThumb: i >= 0 && i < thumbs.length ? thumbs[i] : '',
      backdrop: widget.args.backdrop,
      seriesCoverUrl: widget.args.seriesCoverUrl,
    );
  }

  void _remoteCommand(RemoteCommand c) {
    if (!mounted) return;
    final live = widget.args.isLive;
    if (c.hasAction()) {
      switch (c.action) {
        case RemoteAction.REMOTE_PLAY:
          if (!live) _play();
        case RemoteAction.REMOTE_PAUSE:
          if (!live) _engine.pause();
        case RemoteAction.REMOTE_TOGGLE:
          // A live can't pause: ⏯ is its mute, as on the remote.
          live ? _toggleMute() : _playOrPause();
        case RemoteAction.REMOTE_STOP:
          _exitPlayer();
        case RemoteAction.REMOTE_SKIP:
          _remoteSkip();
        case RemoteAction.REMOTE_NEXT:
          if (_remoteHasNext) _goToEpisode(_currentEpisodeIndex + 1);
        case RemoteAction.REMOTE_PREVIOUS:
          if (_remoteHasPrev) _goToEpisode(_currentEpisodeIndex - 1);
        case RemoteAction.REMOTE_MUTE:
          if (!_muted) _toggleMute();
        case RemoteAction.REMOTE_UNMUTE:
          if (_muted) _toggleMute();
        default:
          break;
      }
    } else if (c.hasSeekTo() && !live) {
      _engine.seek(Duration(milliseconds: (c.seekTo * 1000).round()));
    } else if (c.hasSeekBy() && !live) {
      _seekBy(Duration(milliseconds: (c.seekBy * 1000).round()));
    } else if (c.hasAudioId()) {
      for (final t in _engine.audioTracks) {
        if (t.id == c.audioId) _engine.selectAudioTrack(t);
      }
    } else if (c.hasSubtitleId()) {
      _forcedSubs.userPicked();
      if (c.subtitleId.isEmpty) {
        _engine.selectSubtitleTrack(null);
      } else {
        for (final t in _engine.subtitleTracks) {
          if (t.id == c.subtitleId) _engine.selectSubtitleTrack(t);
        }
      }
    }
  }

  Future<void> _goToEpisode(int newIndex) async {
    if (_resolvingEpisode) return;
    setState(() => _resolvingEpisode = true);
    try {
      await _resolveEpisodeAt(newIndex, _currentEpisodeList,
          _currentEpisodeTitles, _currentSeasonIndex);
    } catch (e) {
      if (kDebugMode) debugPrint('[player] _goToEpisode error: $e');
      if (mounted) {
        setState(() {
          _resolvingEpisode = false;
          _playbackError = 'Impossibile cambiare episodio: ${grpcMessage(e)}';
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _errorOverlayKey.currentState?.requestInitialFocus();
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
      final forward = newIndex >= 0;
      final step = await stepToAdjacentSeason(
        repo,
        pluginId: widget.args.epPluginId,
        allSeasonIds: _allSeasonIds,
        seasonIndex: seasonIndex,
        forward: forward,
      );
      if (step == null) {
        // Something asked to cross a season boundary and there is no season
        // to cross to (the season list never got filled in, the adjacent
        // season has no episodes). Returning quietly left the request
        // vanishing with no message and no change, so say so.
        if (mounted) {
          setState(() {
            _resolvingEpisode = false;
            _playbackError = forward
                ? 'Fine della serie: nessun episodio successivo'
                : 'Nessun episodio precedente';
          });
        }
        return;
      }
      final season = step.episodes;
      final newSeasonIndex = step.seasonIndex;
      final targetIndex = step.episodeIndex;
      final newIds = season.ids;
      final newTitles = season.titles;
      final newThumbs = season.thumbs;
      final newEpNums = season.episodeNumbers;
      final newSeasonNums = season.seasonNumbers;
      if (mounted) {
        setState(() {
          _currentEpisodeList = newIds;
          _currentEpisodeTitles = newTitles;
          _currentEpisodeThumbs = newThumbs;
          _currentEpisodeNumbers = newEpNums;
          _currentSeasonNumbers = newSeasonNums;
          _currentSeasonIndex = newSeasonIndex;
        });
      }
      await _resolveEpisodeAt(targetIndex, newIds, newTitles, newSeasonIndex);
      return;
    }

    final newMediaId = episodeList[newIndex];
    final newTitle =
        newIndex < episodeTitles.length ? episodeTitles[newIndex] : null;

    // Warm path: this exact episode was already resolved in the background
    // near the end of the previous one (see episode_prefetch.dart, shared
    // with mobile/desktop/web) — open the cached URL directly through
    // _startPlayback, skipping getStreams/getDetails/PlaybackBloc entirely
    // so there's no ResolvingMediaStream spinner flash in between. TV never
    // had this at all before every switch used to cold-resolve.
    final prefetched = _prefetcher.cached;
    if (prefetched != null && prefetched.mediaId == newMediaId) {
      _prefetcher.clear();
      _saveProgress();
      _transitioningEpisode = true;
      _currentStreamId = prefetched.streamId;
      _errorGrace.cancel();
      _forgetInterruption();
      _lastPos = Duration.zero;
      _engine.stop();
      _uiCubit.setNextEpisodeSecs(null);
      setState(() {
        _currentEpisodeIndex = newIndex;
        _currentMediaId = newMediaId;
        _currentSourceLabel = prefetched.sourceLabel;
        _currentTitle = prefetched.title ?? newTitle ?? _currentTitle;
        // Per-episode rating/year fields, refreshed here same as the cold
        // path below — falls back to the entry episode's own values (never
        // to 0/"unknown") when this episode's own aren't available, same
        // fallback chain PlaybackArgs.copyWith gives mobile/desktop.
        _rating = (prefetched.rating != null && prefetched.rating! > 0)
            ? prefetched.rating!
            : widget.args.rating;
        _year = (prefetched.year != null && prefetched.year! > 0)
            ? prefetched.year!
            : widget.args.year;
        _currentDurationSeconds = prefetched.durationSeconds;
        _playbackReady = false;
        _coverOutgoing();
        _resolvingEpisode = false;
        _autoAdvanced = false;
        _nextEpisodeDismissed = false;
        _cw.resetForRetry();
      });
      _resumeSeek =
          ResumeSeekController(targetSec: 0, isLive: widget.args.isLive);
      _startPlayback(
        prefetched.resolvedUrl,
        prefetched.httpHeaders,
        {
          if (prefetched.skipTimesJson != null)
            'skip_times': prefetched.skipTimesJson!
        },
      );
      return;
    }
    _prefetcher.clear();

    // Cold path: fetch the stream sources and this episode's own metadata in
    // parallel — the latter is what keeps _rating/_year (and, in turn, every
    // continue-watching write past this point) reporting THIS episode's own
    // values instead of the entry episode's forever (this screen used to
    // never refresh them past the first episode of a session).
    final streamsFuture = repo.getStreams(widget.args.epPluginId, newMediaId);
    DetailsResponse? details;
    try {
      details = await repo
          .getDetails(widget.args.epPluginId, newMediaId, urgent: true)
          .timeout(kPrefetchGetDetailsTimeout);
    } catch (_) {
      // Metadata is a nice-to-have — a stream that still resolves matters.
    }
    final streamsRes = await streamsFuture;
    final sources = streamsRes.sources;

    // Prefer the same source label the user is already watching; if it's
    // unknown (e.g. launched from continue-watching, which carries no
    // label) or this episode doesn't offer it, fall back to the first
    // source and just play — don't bounce to the episode picker mid-binge.
    final match = pickSourceByLabel(sources, _currentSourceLabel);

    if (!mounted) return;

    if (match != null) {
      final ep =
          (details != null && details.hasEpisode()) ? details.episode : null;
      // Final save for the outgoing episode, using the engine's position
      // exactly as it still is right now — must run before stop() (which
      // zeroes it) and before _currentMediaId flips below. The
      // getStreams fetch just above can take a while (a slow plugin), during
      // which the outgoing episode is still genuinely playing and should
      // keep being heartbeat-saved normally — this is why the flag is set
      // here and not any earlier. See _transitioningEpisode's doc; cleared
      // in _startPlayback once the new stream actually attaches.
      _saveProgress();
      _transitioningEpisode = true;
      _currentStreamId = match.id;
      _errorGrace.cancel();
      _forgetInterruption();
      _lastPos = Duration.zero;
      _engine.stop();
      _uiCubit.setNextEpisodeSecs(null);
      setState(() {
        _currentEpisodeIndex = newIndex;
        _currentMediaId = newMediaId;
        _currentSourceLabel = match.label;
        _currentTitle = newTitle ?? _currentTitle;
        _rating = (ep != null && ep.vote > 0) ? ep.vote : widget.args.rating;
        _year = (details != null && details.item.year > 0)
            ? details.item.year
            : widget.args.year;
        _currentDurationSeconds =
            (ep != null && ep.duration > 0) ? ep.duration * 60 : null;
        _playbackReady = false;
        _coverOutgoing();
        _resolvingEpisode = false;
        _autoAdvanced = false;
        _nextEpisodeDismissed = false;
        _cw.resetForRetry();
      });
      // A new episode starts from 0 — don't carry the resume target.
      _resumeSeek =
          ResumeSeekController(targetSec: 0, isLive: widget.args.isLive);
      context.read<PlaybackBloc>().add(
            SelectStreamEvent(
                pluginId: widget.args.epPluginId, streamId: match.id),
          );
    } else {
      // No source at all for the target episode — the screen is about to be
      // replaced by a fresh /episode/ route (below), but still worth a final
      // save for whatever was actually watched here first.
      _saveProgress();
      setState(() => _resolvingEpisode = false);
      _engine.stop();
      context.pushReplacement(
        '/episode/${widget.args.epPluginId}/${Uri.encodeComponent(newMediaId)}',
        extra: {
          'episodeList': episodeList,
          'episodeTitles': episodeTitles,
          'episodeThumbs': _currentEpisodeThumbs,
          'episodeNumbers': _currentEpisodeNumbers,
          'seasonNumbers': _currentSeasonNumbers,
          'episodeIndex': newIndex,
          'allSeasonIds': _allSeasonIds,
          'allSeasonLabels': _allSeasonLabels,
          'seasonIndex': _currentSeasonIndex,
          'sourceLabel': _currentSourceLabel,
          'showTitle': _showTitle,
          'parentId': _parentId,
        },
      );
    }
  }

  // The cover back up and the outgoing episode's markers gone, until the next
  // one has a frame. A stopped engine goes back to 0:00 and keeps showing that
  // frame (Android), and "Salta sigla" came up for the old episode's opening.
  void _coverOutgoing() {
    _videoStarted = false;
    _skipIntervals = const [];
    _activeSkip = null;
    _skipDismissed = false;
    _skipLeft = null;
    _autoplay.newEpisode();
  }

  // ── Input ──────────────────────────────────────────────────────────────────

  void _seekBy(Duration delta) {
    final base = _optimisticSeekTarget ?? _engine.position;
    var target = base + delta;
    if (target.isNegative) target = Duration.zero;
    _engine.seek(target);
    _optimisticSeekTarget = target;
    _optimisticSeekClearTimer?.cancel();
    _optimisticSeekClearTimer = Timer(const Duration(milliseconds: 1200), () {
      _optimisticSeekTarget = null;
    });
  }

  // Same idiom as the overlay-reveal path above: openSettings() alone isn't
  // enough because whatever button was pressed to get here still holds
  // focus in the frame the panel mounts, so the panel's own autofocus is a
  // no-op — explicit requestInitialFocus() after the frame is the fix.
  // "Lingua": the language versions of what's playing, when they are
  // separate streams (see playerLanguageOptions) — fetched for the current
  // episode when the settings panel opens (GetStreams is cached).
  final _languages = PlayerLanguages();
  List<StreamSource> get _langSources => _languages.sources;
  String? get _langFor => _languages.loadedFor;
  String get _langItem => PlayerLanguages.itemOf(
      _currentMediaId, _currentEpisodeList, _currentEpisodeIndex);

  Future<void> _loadLanguages() async {
    if (widget.args.isLive) return;
    if (await _languages.load(widget.args.epPluginId, _langItem,
            playing: _currentEpisodeList.isEmpty ? _currentStreamId : null) &&
        mounted) {
      setState(() {});
    }
  }

  List<StreamSource> get _languageOptions => widget.args.isLive ||
          (widget.args.directUrl ?? '').isNotEmpty ||
          _langFor != _langItem
      ? const []
      : playerLanguageOptions(_langSources,
          audioTracks: _engine.audioTracks.length);

  /// Same title, same position, other language version. A movie's old row
  /// goes from Continue Watching (keyed by stream id, i.e. language); a
  /// series' row is replaced by the server on the next save anyway.
  void _switchLanguage(StreamSource src) {
    final old = _currentStreamId;
    if (src.id == old) return;
    final at = _lastEnginePos.inSeconds;
    // Silent while the new version resolves; nothing to save meanwhile
    // (_transitioningEpisode, cleared when it opens or fails).
    _transitioningEpisode = true;
    _engine.pause();
    _forgetInterruption();
    _closeSettings();
    _currentStreamId = src.id;
    _currentSourceLabel = src.label;
    SourceMemory.remember(
        widget.args.epPluginId, widget.args.parentId, src.label);
    if (widget.args.parentId.isEmpty && old != null && old.isNotEmpty) {
      getIt<MediaRepository>()
          .deleteProgress(providerID: widget.args.epPluginId, playableID: old);
    }
    // Re-armed at the current position — see the error overlay's onRetry.
    _resumeSeek = ResumeSeekController(targetSec: at, isLive: false);
    setState(() {
      _playbackReady = false;
      _videoStarted = false;
    });
    _reresolveCurrent(startSec: at);
  }

  void _openInfo() {
    final s = _cwSnapshot();
    final base = playerInfoBase(
      title: _currentTitle ?? '',
      showTitle: _showTitle,
      seasonNumber: s.seasonNumber,
      episodeNumber: s.episodeNumber,
      year: _year,
      rating: _rating,
      durationSeconds: _knownDurationSeconds > 0
          ? _knownDurationSeconds
          : _engine.duration.inSeconds,
      genres: _genres,
      plot: _plot,
      isLive: widget.args.isLive,
      numbering: EpisodeNumberings.of(s.pluginId, s.parentId),
    );
    final idx = _currentEpisodeIndex;
    final itemId = widget.args.isLive && widget.args.liveMediaId.isNotEmpty
        ? widget.args.liveMediaId
        : (idx >= 0 && idx < _currentEpisodeList.length)
            ? _currentEpisodeList[idx]
            : _currentMediaId;
    _uiCubit.hideOverlay();
    setState(() {
      _info = base;
      _infoDetails = loadPlayerInfo(getIt<MediaRepository>(), base,
          pluginId: widget.args.isLive && widget.args.livePluginId.isNotEmpty
              ? widget.args.livePluginId
              : widget.args.epPluginId,
          itemId: itemId,
          seriesId: _parentId);
    });
  }

  // Back to the controls, focus on them (the panel took it with it).
  void _closeInfo() {
    if (_info == null) return;
    setState(() => _info = null);
    _uiCubit.showOverlay();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.args.isLive) {
        _liveOverlayKey.currentState?.requestInitialFocus();
      } else {
        _overlayKey.currentState?.requestInitialFocus();
      }
    });
  }

  void _openSettings() {
    unawaited(_loadLanguages());
    _uiCubit.openSettings();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _settingsPanelKey.currentState?.requestInitialFocus();
    });
  }

  // Mirrors _openSettings(): closing the panel leaves nothing with real
  // Flutter focus (the panel itself unmounts, taking its focused node with
  // it) — without this, the next arrow key after closing settings was
  // handled as a raw seek/play-pause shortcut by the screen-level Focus
  // instead of visibly landing back on play/pause.
  void _closeSettings() {
    _uiCubit.closeSettings();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.args.isLive) {
        _liveOverlayKey.currentState?.requestInitialFocus();
      } else {
        _overlayKey.currentState?.requestInitialFocus();
      }
    });
  }

  // Single source of truth shared with the central spinner and the overlay
  // controls — "loading" covers both the initial resolve/first-frame wait
  // and any later re-buffering, both cases where play/pause and seek would
  // race the engine's own state instead of doing anything useful.
  bool _isLoadingFor(PlaybackState state, PlayerUiState uiState) {
    final initialLoading = _resolvingEpisode ||
        state is FetchingStreams ||
        state is ResolvingMediaStream ||
        state is PlaybackResolveProgress ||
        (state is PlaybackReady && !_videoStarted) ||
        // Error grace window: a stream.error fired and the grace timer
        // hasn't decided yet. Show the spinner instead of a frozen frame
        // for the ~8s before the error page (if it) appears.
        (_pendingErrorText != null && !_engine.playing);
    return initialLoading || uiState.buffering;
  }

  // "Stai ancora guardando?" (still_watching.dart): the countdown would
  // start the next episode by itself — pause and ask first. Reuses the
  // takeover overlay: same two buttons, same gates on the watchdogs.
  void _askStillWatching() {
    if (!mounted || _takeoverPrompt != null) return;
    _engine.pause();
    _uiCubit.setNextEpisodeSecs(null);
    setState(() {
      _takeoverPrompt = _TakeoverPrompt(
        message: stillWatchingMessage(_showTitle),
        actionLabel: 'Continua',
        backLabel: 'Esci',
        icon: Icons.bedtime_rounded,
        onAction: () {
          setState(() => _takeoverPrompt = null);
          _goToEpisode(_currentEpisodeIndex + 1);
        },
      );
    });
  }

  // Leave the player. A deep link straight to /player has nothing to pop
  // back to — context.pop() there just leaves a black screen — so fall back
  // to /home.
  void _exitPlayer() {
    // Final save before stop(), which zeroes the position — dispose()'s own
    // save then reads 0 and skips, so without this everything since the
    // last 15s heartbeat was lost. Same order as the episode-switch saves in
    // _resolveEpisodeAt. Not while a resume seek is still pending: the
    // position then is the pre-seek one (a few seconds in), which would
    // overwrite the real resume point _markOpened already stored.
    if (!widget.args.isLive && _resumeSeek.isDone) _saveProgress();
    _engine.stop();
    // dispose() (below) calls MediaRepository.releasePlayback() as this
    // screen unmounts — no need to also do it here.
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/home');
    }
  }

  static final _playKeys = {
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.mediaPlay,
    LogicalKeyboardKey.mediaPlayPause,
  };

  static final _seekKeys = {
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.mediaRewind,
    LogicalKeyboardKey.mediaFastForward,
  };
  static final _okKeys = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
  };

  void _commitRemoteSeek() {
    _remoteSeekCommit?.cancel();
    _remoteSeekCommit = null;
    final target = _remoteSeek.release();
    if (target == null) return;
    _engine.seek(target);
    _optimisticSeekTarget = target;
    _optimisticSeekClearTimer?.cancel();
    _optimisticSeekClearTimer = Timer(const Duration(milliseconds: 1200), () {
      _optimisticSeekTarget = null;
    });
    if (mounted) setState(() => _remoteSeekPreview = null);
  }

  // Revealing the controls puts focus on play/pause (or the live overlay's
  // first button), after the frame that mounts them.
  void _revealOverlay() {
    final wasHidden = !_uiCubit.state.overlayVisible;
    _uiCubit.showOverlay();
    if (!wasHidden) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.args.isLive) {
        _liveOverlayKey.currentState?.requestInitialFocus();
      } else {
        _overlayKey.currentState?.requestInitialFocus();
      }
    });
  }

  // The remote, as on the Vega OS player (pileus-vega PlayerScreen) and most
  // TV players:
  // - controls hidden: OK pauses/resumes (and shows them), ←/→ seek ±10 s
  //   at once — held, a preview moves on (30 s steps after six) and the seek
  //   happens on release — any other key just shows the controls;
  // - controls shown: the focused control takes the keys;
  // - Back: closes the settings, then hides the controls while the video
  //   plays, then leaves.
  // A skip-intro button or the next-episode countdown holds focus while the
  // controls are hidden: its own buttons take OK/←/→ then, not this.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;

    // The end of a hidden-controls seek: key up, wherever focus went.
    if (event is KeyUpEvent) {
      if (_seekKeys.contains(key) && _remoteSeek.active) {
        _commitRemoteSeek();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // A skip button or the countdown on screen holds focus (its own buttons
    // take ←/→/OK); otherwise the hidden-controls keys are ours. Not
    // node.hasPrimaryFocus: once the overlay is excluded, focus settles on
    // the route's scope rather than back on this node.
    final hiddenAndOurs = !_uiCubit.state.overlayVisible && !_promptUp;
    final loading = !widget.args.isLive &&
        _isLoadingFor(context.read<PlaybackBloc>().state, _uiCubit.state);
    final blocked = _uiCubit.state.settingsOpen ||
        _playbackError != null ||
        _takeoverPrompt != null;

    // Held ←/→ with the controls hidden: the repeats move the preview.
    if (event is KeyRepeatEvent) {
      if (_seekKeys.contains(key) && _remoteSeek.active && !blocked) {
        _stepRemoteSeek(key);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (!consumeBackEvent()) return KeyEventResult.handled;
      if (_info != null) {
        _closeInfo();
        return KeyEventResult.handled;
      }
      if (_uiCubit.state.settingsOpen) {
        _closeSettings();
        return KeyEventResult.handled;
      }
      if (!blocked && _cancelAutoSkip()) return KeyEventResult.handled;
      final playing = _engine.playing && _videoStarted;
      if (_uiCubit.state.overlayVisible && playing && !blocked && !loading) {
        _uiCubit.hideOverlay();
        return KeyEventResult.handled;
      }
      _exitPlayer();
      return KeyEventResult.handled;
    }

    // The remote's Info key: the info panel, from anywhere in the player.
    if (key == LogicalKeyboardKey.info && !blocked) {
      _info == null ? _openInfo() : _closeInfo();
      return KeyEventResult.handled;
    }
    // The panel keeps its own keys (↑/↓ scroll); nothing else reaches the
    // player while it's open.
    if (_info != null) return KeyEventResult.handled;
    if (_uiCubit.state.settingsOpen) return KeyEventResult.ignored;

    // Belt-and-suspenders alongside _ErrorButton's own onLeft/onRight
    // (error_overlay.dart): those already claim arrow keys before this root
    // handler ever sees them once focus is actually on one of the overlay's
    // buttons, but a key pressed in the brief window before that focus
    // lands must not fall through to a seek/play-pause on a stream that
    // already errored/stopped instead.
    if (blocked) {
      // Focus still on this root node under a prompt/error overlay (its own
      // post-frame focus request can be lost — seen from the live popup):
      // the first key puts focus on the overlay's button instead of doing
      // nothing, which left the remote with Back as the only way out.
      if (!_uiCubit.state.settingsOpen && node.hasPrimaryFocus) {
        if (_takeoverPrompt != null) {
          _takeoverOverlayKey.currentState?.requestInitialFocus();
        } else {
          _errorOverlayKey.currentState?.requestInitialFocus();
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // At the end of the file the banner holds focus, and ⏯ would only show
    // the controls.
    if (_playKeys.contains(key) && _playNextFromEnd()) {
      return KeyEventResult.handled;
    }

    if (hiddenAndOurs && !widget.args.isLive && _videoStarted) {
      if (_seekKeys.contains(key)) {
        if (!loading) _stepRemoteSeek(key);
        return KeyEventResult.handled;
      }
      if (_okKeys.contains(key) ||
          key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.mediaPlayPause) {
        if (!loading) _playOrPause();
        _revealOverlay();
        return KeyEventResult.handled;
      }
    }

    // ⏯ on a live, which can't pause, turns the sound off and on (as on the
    // Vega OS player); the corner icon shows it with the controls hidden.
    if (widget.args.isLive && key == LogicalKeyboardKey.mediaPlayPause) {
      _toggleMute();
      return KeyEventResult.handled;
    }

    if (!_uiCubit.state.overlayVisible) {
      // Any other key (↑/↓, or anything on a live) brings up the controls.
      _revealOverlay();
      return KeyEventResult.handled;
    }
    _uiCubit.showOverlay();

    switch (key) {
      case LogicalKeyboardKey.space:
      case LogicalKeyboardKey.mediaPlayPause:
        if (!widget.args.isLive && !loading) _playOrPause();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
      // A TV remote's dedicated fast-forward button (see
      // docs/TIZEN_WEBOS.md) — same ±10s nudge as arrowRight/Left, not a
      // real scrub speed, same as every other seek entry point in this
      // overlay.
      case LogicalKeyboardKey.mediaFastForward:
        if (!widget.args.isLive && !loading) {
          _seekBy(const Duration(seconds: 10));
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.mediaRewind:
        if (!widget.args.isLive && !loading) {
          _seekBy(const Duration(seconds: -10));
        }
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _stepRemoteSeek(LogicalKeyboardKey key) {
    final dir = key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.mediaFastForward
        ? 1
        : -1;
    final base = _optimisticSeekTarget ?? _engine.position;
    if (!_remoteSeek.press(dir, base, _engine.duration)) return;
    setState(() => _remoteSeekPreview = _remoteSeek.target);
    // A lost key up (seen on HDMI-CEC remotes) must not leave the preview up
    // forever: no new step for this long counts as released.
    _remoteSeekCommit?.cancel();
    _remoteSeekCommit =
        Timer(const Duration(milliseconds: 900), _commitRemoteSeek);
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final sz = MediaQuery.sizeOf(context);

    return BlocProvider<PlayerUiCubit>.value(
      value: _uiCubit,
      child: BlocListener<PlaybackBloc, PlaybackState>(
        listener: (context, state) {
          if (state is PlaybackReady) {
            perf('screen: got PlaybackReady → _startPlayback');
            if (state.streamId.isNotEmpty) _currentStreamId = state.streamId;
            if (state.sourceLabel.isNotEmpty) {
              _currentSourceLabel = state.sourceLabel;
            }
            _startPlayback(state.resolvedUrl, state.httpHeaders, state.extra,
                format: state.format);
          }
          if (state is PlaybackRetrying) {
            ScaffoldMessenger.of(context)
              ..clearSnackBars()
              ..showSnackBar(SnackBar(
                content: Text('Tentativo ${state.attempt} di ${state.of}…'),
                backgroundColor: Colors.orange.shade800,
                duration: const Duration(seconds: 4),
              ));
          }
          if (state is PlaybackFailed) {
            if (_tryLiveFailover()) return;
            setState(() {
              _playbackError = state.errorMessage;
              _scheduleAutoRetry();
            });
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _errorOverlayKey.currentState?.requestInitialFocus();
            });
            // A resolve failure after _resolveEpisodeAt already set
            // _transitioningEpisode (stream resolution errored out before
            // ever reaching PlaybackReady/_startPlayback, which is otherwise
            // the only place that clears it) must not leave the heartbeat/
            // dispose save disabled for the rest of the session.
            _transitioningEpisode = false;
          }
          if (state is PlaybackPlayingElsewhere) {
            _forgetInterruption();
            setState(() {
              _takeoverPrompt = _TakeoverPrompt(
                message: state.message,
                actionLabel: 'Guarda qui',
                backLabel: 'Annulla',
                onAction: () {
                  setState(() => _takeoverPrompt = null);
                  context.read<PlaybackBloc>().add(SelectStreamEvent(
                        pluginId: state.pluginId,
                        streamId: state.streamId,
                        startPositionSec: state.startPositionSec,
                        takeOver: true,
                      ));
                },
              );
            });
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _takeoverOverlayKey.currentState?.requestInitialFocus();
              }
            });
            _transitioningEpisode = false;
          }
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Focus(
            autofocus: true,
            onKeyEvent: _onKey,
            child: GestureDetector(
              onTap: () {
                if (_info != null) {
                  _closeInfo();
                } else if (_uiCubit.state.settingsOpen) {
                  _closeSettings();
                } else {
                  _uiCubit.showOverlay();
                }
              },
              child: Stack(
                children: [
                  // ── Video / Audio artwork ─────────────────────────────
                  // Always painted (never Offstage) even before the first
                  // frame arrives — the opaque black cover below hides it
                  // visually instead. Keeping the video view genuinely
                  // painted at all times avoids the platform surface being
                  // reclaimed before the first frame lands (seen on live
                  // streams, which reach a first frame later than VOD).
                  // RepaintBoundary: isolate the video/artwork layer from the
                  // overlay, subtitle view and fade cover stacked on top —
                  // their repaints (spinner, seek bar, opacity tweens) then
                  // don't force the compositor to re-touch this layer.
                  RepaintBoundary(
                    child: widget.args.isAudio
                        ? PlayerAudioArtwork(
                            poster: widget.args.poster,
                            title: _currentTitle,
                            artist: widget.args.artist,
                          )
                        : _engine.buildView(),
                  ),

                  // ── Cover fino al primo frame ─────────────────────────
                  // The title's picture, darkened (PlayerLoadingBackdrop) —
                  // no text here: the TV overlay above already shows the
                  // title and the controls while loading. Audio keeps the
                  // plain black, its artwork view is the picture.
                  IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _videoStarted ? 0.0 : 1.0,
                      duration:
                          AppScale.motion(const Duration(milliseconds: 400)),
                      child: widget.args.isAudio
                          ? Container(color: Colors.black)
                          : PlayerLoadingBackdrop(
                              imageUrl: _currentEpisodePoster(),
                              // The one line the TV overlay doesn't show.
                              notice: _videoStartedOnce
                                  ? ''
                                  : widget.args.languageNotice,
                            ),
                    ),
                  ),

                  // ── Player overlay (VOD o Live) ───────────────────────
                  // RepaintBoundary so the overlay's own animations (fade,
                  // seek bar, spinner) repaint only this layer, not the whole
                  // player Stack.
                  RepaintBoundary(
                    child: BlocBuilder<PlaybackBloc, PlaybackState>(
                      builder: (context, blocState) {
                        return BlocBuilder<PlayerUiCubit, PlayerUiState>(
                          buildWhen: (p, c) =>
                              p.overlayVisible != c.overlayVisible ||
                              p.settingsOpen != c.settingsOpen ||
                              p.buffering != c.buffering ||
                              p.bufferingPercent != c.bufferingPercent ||
                              // onNavigateToSkip below.
                              (p.nextEpisodeSecs == null) !=
                                  (c.nextEpisodeSecs == null),
                          builder: (context, uiState) {
                            // Play/pause, ±10s skip and the seek bar all get
                            // disabled while this is true — starting/committing a
                            // seek during buffering just piles more buffering on
                            // top, and toggling play/pause mid-resolve/mid-rebuffer
                            // races the engine's own state transitions.
                            // With the error page up nothing is on its way:
                            // its spinner showed through, behind the title.
                            final failed = _playbackError != null;
                            final loading =
                                !failed && _isLoadingFor(blocState, uiState);
                            final ready =
                                _videoStarted && blocState is PlaybackReady;
                            // While loading, the overlay must stay on screen
                            // unconditionally (not gated by overlayVisible/
                            // auto-hide) — its center button is the app's one
                            // loading spinner now (see PlayerOverlay's
                            // statusMessage/loading), so hiding the overlay
                            // during resolve/buffering hid the spinner too.
                            // Once the video actually starts, normal
                            // show/hide-on-activity behavior takes back over.
                            final visible = _info == null &&
                                !failed &&
                                (loading ||
                                    (ready &&
                                        uiState.overlayVisible &&
                                        !uiState.settingsOpen));

                            final overlay = widget.args.isLive
                                ? PlayerLiveOverlay(
                                    key: _liveOverlayKey,
                                    title: _currentTitle,
                                    sourceLabel: _currentSourceLabel,
                                    liveSources: widget.args.liveSources,
                                    liveSourceLabels:
                                        widget.args.liveSourceLabels,
                                    liveSourcePaths:
                                        widget.args.liveSourcePaths,
                                    livePluginId: widget.args.livePluginId,
                                    liveMediaId: widget.args.liveMediaId,
                                    onBack: _exitPlayer,
                                    onSwitchSource: (srcId, srcLabel) =>
                                        _switchLiveSourceTo(srcId),
                                    onOpenSettings: _openSettings,
                                    onOpenInfo: _openInfo,
                                    onRestart: _restartPlayerInPlace,
                                    onToggleMute: _toggleMute,
                                    muted: _muted,
                                    // Initial load AND any mid-stream
                                    // rebuffer — the live overlay has no
                                    // other loading cue.
                                    loading: loading,
                                    statusMessage:
                                        blocState is PlaybackResolveProgress
                                            ? blocState.message
                                            : null,
                                    statusKind:
                                        blocState is PlaybackResolveProgress
                                            ? blocState.status
                                            : null,
                                    buffering: uiState.buffering,
                                    bufferingPercent: uiState.bufferingPercent,
                                  )
                                : PlayerOverlay(
                                    key: _overlayKey,
                                    engine: _engine,
                                    onPlayPause: _playOrPause,
                                    title: _currentTitle,
                                    episodeIndex: _currentEpisodeIndex,
                                    episodeCount: _currentEpisodeList.length,
                                    episodeLabel: _overlayEpisodeLabel(),
                                    onBack: _exitPlayer,
                                    onOpenSettings: _openSettings,
                                    onOpenInfo: _openInfo,
                                    onActivity: () => _uiCubit.showOverlay(),
                                    onNavigateToSkip: _promptUp && _videoStarted
                                        ? () => _focusPrompt(evenFromBar: true)
                                        : null,
                                    onPrevEpisode: !_resolvingEpisode &&
                                            (_currentEpisodeIndex > 0 ||
                                                (_currentSeasonIndex > 0 &&
                                                    _allSeasonIds.isNotEmpty))
                                        ? () => _goToEpisode(
                                            _currentEpisodeIndex - 1)
                                        : null,
                                    onNextEpisode: !_resolvingEpisode &&
                                            (_currentEpisodeIndex <
                                                    _currentEpisodeList.length -
                                                        1 ||
                                                (_currentSeasonIndex <
                                                        _allSeasonIds.length -
                                                            1 &&
                                                    _allSeasonIds.isNotEmpty))
                                        ? () => _goToEpisode(
                                            _currentEpisodeIndex + 1)
                                        : null,
                                    skipIntervals: _skipIntervals,
                                    knownDurationSeconds: _knownDurationSeconds,
                                    loading: loading,
                                    active: visible,
                                    statusMessage:
                                        blocState is PlaybackResolveProgress
                                            ? blocState.message
                                            : null,
                                    statusKind:
                                        blocState is PlaybackResolveProgress
                                            ? blocState.status
                                            : null,
                                    buffering: uiState.buffering,
                                    bufferingPercent: uiState.bufferingPercent,
                                  );

                            return ExcludeFocus(
                              excluding: !visible,
                              child: IgnorePointer(
                                ignoring: !visible,
                                child: AnimatedOpacity(
                                  opacity: visible ? 1.0 : 0.0,
                                  duration: AppScale.motion(
                                      const Duration(milliseconds: 300)),
                                  child: overlay,
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),

                  // ── Live muted, controls hidden: a corner icon ─────────
                  if (_muted)
                    Positioned(
                      top: sz.height * (40 / 1080),
                      right: sz.height * (48 / 1080),
                      child: IgnorePointer(
                        child: BlocBuilder<PlayerUiCubit, PlayerUiState>(
                          bloc: _uiCubit,
                          buildWhen: (a, b) =>
                              a.overlayVisible != b.overlayVisible,
                          builder: (context, ui) => ui.overlayVisible
                              ? const SizedBox.shrink()
                              : Container(
                                  padding:
                                      EdgeInsets.all(sz.height * (12 / 1080)),
                                  decoration: const BoxDecoration(
                                    color: Color(0x8C000000),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(Icons.volume_off_rounded,
                                      color: Colors.white,
                                      size: sz.height * (30 / 1080)),
                                ),
                        ),
                      ),
                    ),

                  // ── ←/→ seek preview (controls hidden) ────────────────
                  // Where a held ←/→ will land, "mm:ss / mm:ss" bottom
                  // centre, as on the Vega player (_onKey / RemoteSeek).
                  if (_remoteSeekPreview != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: sz.height * (64 / 1080),
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: EdgeInsets.symmetric(
                                horizontal: sz.height * (24 / 1080),
                                vertical: sz.height * (12 / 1080)),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.7),
                              borderRadius: BorderRadius.circular(
                                  sz.height * (12 / 1080)),
                            ),
                            child: Text(
                              '${formatPlaybackDuration(_remoteSeekPreview!)}'
                              ' / ${formatPlaybackDuration(_engine.duration)}',
                              style: TextStyle(
                                color: AppTheme.textHigh,
                                fontSize: sz.height * (28 / 1080),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                  // ── Skip button ───────────────────────────────────────
                  if (_remoteSkipShown)
                    Builder(builder: (_) {
                      // On the ending/outro, if there's a next episode, this
                      // becomes "jump to next episode" instead of "skip to
                      // the end of this one" — matches how binge-watching
                      // apps behave once the credits roll.
                      final outroToNext = _activeSkip!.type == SkipType.ed &&
                          _hasNextEpisode &&
                          !_resolvingEpisode;
                      return Positioned(
                        right: sz.width * 0.025,
                        bottom: sz.height * kSkipButtonBottom,
                        child: SkipIntroButton(
                          key: _skipIntroKey,
                          label: outroToNext
                              ? 'Prossimo episodio'
                              : skipLabel(_activeSkip!, _skipLeft),
                          icon: outroToNext
                              ? Icons.skip_next_rounded
                              : Icons.fast_forward_rounded,
                          onSkip: _skipNow,
                          onDismiss: _dismissSkip,
                          onExit: _promptToBar,
                        ),
                      );
                    }),

                  // ── Next episode countdown banner ─────────────────────
                  BlocBuilder<PlayerUiCubit, PlayerUiState>(
                    buildWhen: (p, c) => p.nextEpisodeSecs != c.nextEpisodeSecs,
                    builder: (context, uiState) {
                      if (uiState.nextEpisodeSecs == null || !_videoStarted) {
                        return const SizedBox.shrink();
                      }
                      final nextTitle = _currentEpisodeIndex + 1 <
                              _currentEpisodeTitles.length
                          ? _currentEpisodeTitles[_currentEpisodeIndex + 1]
                          : null;
                      return Positioned(
                        right: sz.width * 0.025,
                        bottom: sz.height * kSkipButtonBottom,
                        child: _NextEpisodeBanner(
                          key: _nextEpisodeKey,
                          secsRemaining: uiState.nextEpisodeSecs!,
                          nextTitle: nextTitle,
                          nextKind: _currentEpisodeIndex + 1 <
                                  _currentEpisodeList.length
                              ? episodeKindOf(widget.args.epPluginId,
                                  _currentEpisodeList[_currentEpisodeIndex + 1])
                              : '',
                          onExit: _promptToBar,
                          onPlay: () {
                            _uiCubit.setNextEpisodeSecs(null);
                            _goToEpisode(_currentEpisodeIndex + 1);
                          },
                          onDismiss: () {
                            _uiCubit.setNextEpisodeSecs(null);
                            setState(() {
                              _nextEpisodeDismissed = true;
                              _skipDismissed = true;
                            });
                          },
                        ),
                      );
                    },
                  ),

                  // ── Settings panel ────────────────────────────────────
                  BlocBuilder<PlayerUiCubit, PlayerUiState>(
                    buildWhen: (p, c) => p.settingsOpen != c.settingsOpen,
                    builder: (context, uiState) {
                      if (!uiState.settingsOpen) return const SizedBox.shrink();
                      return PlayerSettingsPanel(
                        key: _settingsPanelKey,
                        engine: _engine,
                        volume: _volume,
                        onClose: _closeSettings,
                        onAudioTrackSelected: (t) =>
                            _audioPref.remember(t.label),
                        onSubtitlesPicked: _forcedSubs.userPicked,
                        languages: _languageOptions,
                        currentStreamId: _currentStreamId,
                        onLanguageSelected: _switchLanguage,
                        showSpeed: !widget.args.isLive,
                        onVolumeChanged: (v) {
                          setState(() => _volume = v);
                          _engine.setVolume(v);
                        },
                      );
                    },
                  ),

                  // ── Info panel ────────────────────────────────────────
                  if (_info != null)
                    PlayerInfoPanel(
                      base: _info!,
                      details: _infoDetails,
                      tv: true,
                      onClose: _closeInfo,
                    ),

                  // ── In-player error overlay ───────────────────────────
                  if (_playbackError != null)
                    _InPlayerErrorOverlay(
                      key: _errorOverlayKey,
                      error: _playbackError!,
                      retrying: _autoRetry.pending,
                      onRetry: () {
                        _autoRetry.reset();
                        _reopenAfterError();
                      },
                      onExit: _exitPlayer,
                    ),

                  // ── Playback taken over by another device ─────────────
                  if (_takeoverPrompt != null)
                    _TakeoverOverlay(
                      key: _takeoverOverlayKey,
                      prompt: _takeoverPrompt!,
                      onBack: _exitPlayer,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
