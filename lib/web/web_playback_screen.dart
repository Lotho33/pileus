import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart' show kDebugMode;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:web/web.dart' as web;

import '../core/motion.dart';
import '../core/app_lifecycle.dart';
import '../core/di/injection.dart';
import '../core/utils/metrics.dart';
import '../core/utils/perf_log.dart' show kPerfDiagnostics;
import '../core/grpc/clients/media_client.dart' show StreamSource;
import '../features/audio/audio_controller.dart';
import '../features/media/data/media_repository.dart';
import '../features/settings/data/autoplay_options.dart';
import '../features/settings/data/settings_repository.dart';
import '../core/grpc/episode_numbering.dart';
import '../features/player/player_info.dart';
import '../features/remote/remote_cast.dart';
import '../features/player/presentation/widgets/player_audio_artwork.dart';
import '../features/player/presentation/widgets/player_info_panel.dart';
import '../features/player/bloc/playback_bloc.dart';
import '../features/player/bloc/playback_event.dart';
import '../features/player/bloc/playback_state.dart';
import '../features/player/audio_lang_pref.dart';
import '../features/player/autoplay.dart';
import '../features/player/forced_subtitles.dart';
import '../features/player/engine/buffer_policy.dart' show hlsJsBuffer;
import '../features/player/engine/media_track.dart';
import '../features/player/engine/playback_speed.dart';
import '../features/player/upstream_speed.dart';
import '../features/player/cw_progress.dart';
import '../features/player/episode_nav.dart';
import '../features/player/player_languages.dart';
import '../features/media/episode_kind.dart';
import '../features/player/playback_episode_list.dart';
import '../features/player/still_watching.dart';
import '../features/player/source_continuity.dart' show inferSourceLabel;
import '../features/player/episode_poster.dart';
import '../features/player/episode_prefetch.dart';
import '../features/player/live_stall_watchdog.dart';
import '../features/player/live_sync.dart';
import '../features/player/models/playback_args.dart';
import '../features/player/models/skip_interval.dart';
import '../features/player/next_episode_countdown.dart';
import '../features/player/player_tuning.dart';
import '../features/player/progress_heartbeat.dart';
import '../features/player/presentation/widgets/pointer_next_episode_banner.dart';
import '../features/player/presentation/widgets/pointer_skip_button.dart';
import '../features/player/profile_lease_conflict.dart';
import '../features/player/resume_seek.dart';
import '../features/player/live_failover.dart';
import '../features/player/source_preference.dart';
import '../shared/player/media_session.dart';
import '../shared/player/player_loading_backdrop.dart';

/// Gated the same way as the rest of the app's diagnostics (perf_log.dart,
/// playback_bloc.dart) — these 5 call sites used to be plain `debugPrint`,
/// which (unlike an `assert`/`kDebugMode`-guarded block) ships in release
/// builds too and, for the ones logging a resolved stream URL, leaks it to
/// anyone with the browser's devtools open.
void _dlog(String message) {
  if (kDebugMode || kPerfDiagnostics) debugPrint(message);
}

// ── hls.js interop ─────────────────────────────────────────────────────────
// hls.min.js is bundled in web/ and loaded from index.html (a <script> tag),
// so `globalThis.Hls` is defined by the time the app runs. It's only needed
// where the browser can't play HLS natively (Chrome/Firefox); Safari plays
// HLS in a bare <video> and this stays dormant.

@JS('Hls')
external JSAny? get _hlsGlobal;

@JS('Hls.isSupported')
external bool _hlsIsSupportedRaw();

// Safari and every iOS browser report Apple as the vendor (Chromium says
// "Google Inc.", Firefox "").
bool get _isAppleWebKit => web.window.navigator.vendor.contains('Apple');

bool get _hlsUsable {
  if (_hlsGlobal == null) return false;
  try {
    return _hlsIsSupportedRaw();
  } catch (_) {
    return false;
  }
}

@JS('Hls')
extension type _Hls._(JSObject _) implements JSObject {
  external factory _Hls([_HlsConfig? config]);
  external void loadSource(String url);
  external void attachMedia(web.HTMLVideoElement media);
  external void destroy();
  external void on(String event, JSFunction listener);
  // Tracks of the stream (the "Tracce" menu): index into the list; -1 on
  // subtitleTrack = none.
  external JSArray<_HlsMediaTrack> get audioTracks;
  external int get audioTrack;
  external set audioTrack(int index);
  external JSArray<_HlsMediaTrack> get subtitleTracks;
  external int get subtitleTrack;
  external set subtitleTrack(int index);
  external set subtitleDisplay(bool show);
  // Automatic quality: the variants, and the highest index ABR may pick
  // (-1 = no cap) — the measured upstream speed's cap.
  external JSArray<_HlsLevel> get levels;
  external set autoLevelCapping(int index);
}

extension type _HlsLevel._(JSObject _) implements JSObject {
  external int? get height;
}

// One entry of hls.js's audioTracks/subtitleTracks — only the fields read.
extension type _HlsMediaTrack._(JSObject _) implements JSObject {
  external String? get name;
  external String? get lang;
  // FORCED=YES on the rendition (hls.js MediaPlaylist.forced).
  external bool? get forced;
}

// Track list changes and switches — refresh the "Tracce" menu.
const _hlsTrackEvents = [
  'hlsAudioTracksUpdated',
  'hlsAudioTrackSwitched',
  'hlsSubtitleTracksUpdated',
  'hlsSubtitleTrackSwitch',
];

// hls.js's own constructor config — only the one field this needs.
// `startPosition` (seconds, default -1 = hls.js's own "from the start/live
// edge") is hls.js's contract-level "open at position" hook, the same role
// mk.Media.start plays for mpv and BetterPlayerConfiguration/seekTo plays
// for ExoPlayer — see PlayerEngine.open's own doc. Passed once at
// construction time only, so — unlike mpv's `start` property (see
// player_engine.dart) — there's nothing to leak into a later _Hls() built
// fresh for the next episode/retry.
// maxBufferLength / maxMaxBufferLength (seconds): the "Riserva di
// riproduzione" setting — see buffer_policy.dart's hlsJsBuffer. Omitted
// named arguments are left out of the JS object, so hls.js keeps its own
// default for anything not passed.
extension type _HlsConfig._(JSObject _) implements JSObject {
  external factory _HlsConfig({
    double startPosition,
    double maxBufferLength,
    double maxMaxBufferLength,
  });

  // Live only — the same distance from the edge as every other device (the
  // server's HOLD-BACK is three segments): start and stay
  // [liveSyncDurationCount] segments back, catch up at up to
  // [maxLiveSyncPlaybackRate] (hls.js' default 1 leaves it off), and jump
  // back once more than [liveMaxLatencyDurationCount] segments behind.
  external set liveSyncDurationCount(int segments);
  external set maxLiveSyncPlaybackRate(double rate);
  external set liveMaxLatencyDurationCount(int segments);
}

// hls.js's error-event payload — only the fields read here. `type`/`details`
// are its own error taxonomy (e.g. "networkError"/"manifestLoadError",
// "mediaError"/"bufferStalledError"); `fatal` is whether hls.js gave up on
// this instance entirely vs. is retrying/recovering on its own. `response`
// is only present on network errors (HTTP status + a text body, useful for
// telling a 403/CORS rejection from a genuine timeout).
extension type _HlsErrorData._(JSObject _) implements JSObject {
  external String? get type;
  external String? get details;
  external bool? get fatal;
  external _HlsErrorResponse? get response;
}

extension type _HlsErrorResponse._(JSObject _) implements JSObject {
  external int? get code;
  external String? get text;
}

extension type _HlsManifestParsedData._(JSObject _) implements JSObject {
  external JSArray? get levels;
}

// hls.js's own event-name constants (Hls.Events.*) — these values are the
// literal strings every hls.js release uses; hardcoded rather than pulled
// off the JS object to dodge extension-type static-getter interop for a
// handful of constants.
const _hlsErrorEvent = 'hlsError';
const _hlsManifestParsedEvent = 'hlsManifestParsed';
// Minimal lifecycle trace, not full hls.js debug logging (which is far
// noisier): confirms whether hls.js ever attempts to load a level/fragment
// after parsing the manifest at all — useful when a master playlist parses
// and rewrites fine server-side but nothing past it ever reaches the
// server.
const _hlsTraceEvents = [
  'hlsLevelLoading',
  'hlsLevelLoaded',
  'hlsFragLoading',
  'hlsFragLoaded',
];

/// hls.js's own taxonomy is English, and its `details`/`type` were shown to
/// the user verbatim — an Italian UI reading "Riproduzione interrotta
/// (manifestLoadError)." says nothing actionable. The handful of codes that
/// can reach the fatal-error overlay get an Italian wording; anything else
/// falls back to a generic message, since the raw code is already in the
/// `_dlog` line at the error listener for whoever debugs it.
String _hlsFatalMessage(_HlsErrorData data) {
  switch (data.details ?? data.type ?? '') {
    case 'manifestLoadError':
      return 'il manifesto del video non è raggiungibile';
    case 'manifestParseError':
    case 'manifestKeyError':
      return 'il manifesto del video non è valido';
    case 'networkError':
      return 'la connessione al server è caduta';
    case 'mediaError':
      return 'il video non viene riprodotto';
    default:
      return 'errore di riproduzione';
  }
}

/// Web player — a plain HTML5 `<video>` behind an [HtmlElementView].
///
/// SPIKE-LEVEL. Known limits (see docs/WEB.md):
///  * HLS: native on Apple's WebKit (Safari, iOS), else hls.js
///    (bundled). Progressive MP4/WebM plays directly everywhere.
///  * `<video>` can't send custom HTTP headers, so header-authenticated
///    streams won't load. The mycelium proxy is expected to hand back a
///    directly-playable URL.
///  * Uses the browser's own transport controls for now.
class WebPlaybackScreen extends StatelessWidget {
  final String pluginId;
  final String mediaId;
  final Map<String, dynamic>? extra;

  const WebPlaybackScreen({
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
      child: _View(pluginId: pluginId, mediaId: mediaId, args: args),
    );
  }
}

class _View extends StatefulWidget {
  final String pluginId;
  final String mediaId;
  final PlaybackArgs args;
  const _View(
      {required this.pluginId, required this.mediaId, required this.args});

  @override
  State<_View> createState() => _ViewState();
}

class _ViewState extends State<_View> {
  // Set once by _onVideoElementCreated — `late` throws loudly rather than
  // misbehaving silently. It is NOT set before every callback of this State:
  // on the direct-URL path (a finished download, download_playback.dart) the
  // bloc answers UseDirectUrlEvent with PlaybackReady without any I/O, so
  // _onReady lands on the BlocListener within a few microtasks, while the
  // <video> platform view still needs a SystemChannels.platform_views round
  // trip. _videoReady gates every dereference that can run first, and the
  // source PlaybackReady resolved meanwhile waits in _pendingSourceUrl for
  // _onVideoElementCreated to attach it.
  late web.HTMLVideoElement _video;
  bool _videoReady = false;
  String? _pendingSourceUrl;
  Duration? _pendingSourcePosition;

  _Hls? _hls;
  late final _heartbeat = ProgressHeartbeat(
      isLive: widget.args.isLive, onSave: () => _saveProgress());
  // Live without hls.js (Safari's own HLS: iOS, the iOS PWA): nothing
  // steers it back to the shared distance from the edge — LiveSync does,
  // from the <video>'s seekable end. hls.js does it itself (_HlsConfig).
  final _liveSync = LiveSync();
  Timer? _liveSyncTimer;
  // "Tracce": the stream's audio and subtitle tracks, from hls.js (the
  // browser's native HLS — Safari — has its own menu in the video controls).
  // MediaTrack.raw is the hls.js index. Same remembered audio language as
  // the other players (AudioLangPref).
  late final _audioPref = AudioLangPref(
      () => (pluginId: widget.args.epPluginId, seriesId: widget.args.parentId));
  List<MediaTrack> _audioTracks = const [];
  List<MediaTrack> _subTracks = const [];
  int _audioIdx = -1;
  int _subIdx = -1;
  bool _opened = false;
  // First real frame AND (if applicable) the resume seek confirmed landed —
  // see _onTimeUpdate's own gate and kResumeCoverSafetyTimeout's doc. Drives
  // the black cover in build() (mirrors TV's own "Cover nera fino al primo
  // frame", the one thing web never had — this platform has no PlayerEngine
  // to reveal a poster/black behind, just the bare <video> element).
  bool _videoStarted = false;

  // iOS (iPhone and iPad): the video's own native player is the only real
  // fullscreen — see _PhoneLandscape. True once it has been shown for this
  // player, which hides the big "Schermo intero" button (the top bar keeps
  // a small one).
  bool _nativeFullscreenSeen = false;
  // Backstop for _videoStarted's own resume-confirmation gate — re-armed on
  // every _attachSource, cancelled the moment _videoStarted flips on its
  // own.
  Timer? _resumeCoverSafetyTimer;

  // ── episode navigation / skip markers / CW closing / live watchdog ───────
  // See episode_nav.dart/skip_interval.dart/live_stall_watchdog.dart.
  late String _curMediaId = widget.mediaId;
  // The stream (source/language) playing — learnt from PlaybackReady.streamId
  // or the prefetch, null until known. Continue Watching stores it rather
  // than the bare media id, which would resume in the plugin's default
  // language (source_continuity.dart) — same as the other 3 players.
  late String? _curStreamId = (widget.args.directStreamId?.isNotEmpty ?? false)
      ? widget.args.directStreamId
      : null;
  String get _cwId => _curStreamId ?? _curMediaId;
  // NOT final — the warm path in _openEpisode reassigns this to whatever
  // label EpisodePrefetcher actually matched (it falls back to the first
  // available source if the current label has no equivalent on the next
  // episode), same as mobile/desktop. A stray `final` here was caught before
  // ever shipping — it's the exact same LateInitializationError
  // class of bug the desktop port had with `_progress`, see
  // desktop_playback_screen.dart's doc on that field. On the cold path this
  // still just keeps asking InitializeVideoEvent for the same label as
  // before, unchanged.
  late String _curSourceLabel = widget.args.sourceLabel;
  final _forcedSubs = ForcedSubtitles();
  // Live with several nodes: on a failure that won't recover, move to the
  // next node instead of the error page (live_failover.dart).
  late final LiveFailover? _liveFailover = widget.args.isLive
      ? LiveFailover(widget.args.liveSources,
          current: widget.args.directStreamId ?? widget.mediaId)
      : null;
  late String _curTitle = widget.args.title ?? '';
  // The first frame of this player has been seen — from then on a loading
  // cover is an episode switch, not the resume the screen was opened for.
  bool _startedOnce = false;

  // Under the spinner and as the cover until the first frame — see
  // PlayerLoadingBackdrop.
  Widget _loadingBackdrop() => PlayerLoadingBackdrop(
        imageUrl: _currentEpisodePoster(),
        title: _curTitle,
        subtitle: widget.args.subtitle,
        resumeAtSeconds:
            widget.args.isLive || _startedOnce ? 0 : widget.args.seekTo,
        notice: _startedOnce ? '' : widget.args.languageNotice,
      );
  // Fresh per-episode rating/year once known — null means "nothing fresher
  // than widget.args yet", read with a `?? widget.args.rating`/`.year`
  // fallback at every continue-watching write site. Without this, every CW
  // write past the first episode of a session would keep reporting the
  // *first* episode's rating/year forever — _currentEpisodePoster()/
  // _currentSeasonNumber()/_currentEpisodeNumber() below already got this
  // right by reading _nav fresh each time, rating/year just got missed.
  double? _curRating;
  int? _curYear;
  late final EpisodeNavState _nav = EpisodeNavState.fromArgs(widget.args);
  // Title/artwork and play/pause/±10s/episode keys in the system's media
  // controls (browser, TV remote) — see PlayerMediaSession.
  final _mediaSession = PlayerMediaSession();
  // Engine-agnostic and shared verbatim with mobile/desktop/TV — see
  // episode_prefetch.dart.
  late final _prefetcher = EpisodePrefetcher(
      repo: getIt<MediaRepository>(), pluginId: widget.pluginId);
  // Reassigned to a fresh (targetSec: 0) instance on every episode switch,
  // same as mobile/desktop/TV — see ResumeSeekController.
  late ResumeSeekController _resumeSeek;
  bool _resolvingEpisode = false;
  // True from the moment _openEpisode starts switching to a new episode
  // until _onReady confirms the new stream has actually attached. Guards
  // _saveProgress (heartbeat/dispose/backgrounding) against firing in that
  // window: without it, a 15s tick or a dispose-on-exit landing while the
  // old <video> was still mid-teardown wrote the *new* episode's identity
  // with the *old* episode's stale position (audit finding).
  bool _transitioningEpisode = false;
  bool _autoAdvanced = false;
  bool _nextEpisodeDismissed = false;
  int? _nextEpisodeSecs;
  // Continue Watching bookkeeping shared with the other 3 players
  // (cw_progress.dart) — engine-agnostic, fed _video's position/duration.
  late final ContinueWatchingTracker _cw = ContinueWatchingTracker(
    snapshot: _cwSnapshot,
    isLive: widget.args.isLive,
    enabled: widget.args.keepsProgress,
    onPlaybackElsewhere: _onPlaybackTakenOver,
  );

  List<SkipInterval> _skipIntervals = const [];
  SkipInterval? _activeSkip;
  bool _skipDismissed = false;
  // The profile's "autoplay" choices; _skipLeft: the seconds counted on
  // «Salta sigla» before it skips by itself.
  late final _autoplay = PlayerAutoplay(getIt<SettingsRepository>(),
      enabled: !widget.args.isLive && !widget.args.isAudio);
  int? _skipLeft;

  // Audit finding A3: a fatal error after the stream had already opened
  // (token expiry, a decode error, a blocked mid-stream request) used to
  // only _dlog and leave the user on a frozen/black frame with no way to
  // retry short of leaving the player entirely.
  String? _fatalError;

  // The native <video> element's own 'error' event fires on the very first
  // failure with no internal retry of its own — unlike hls.js's `fatal`
  // flag (see the listener below), which only ever fires *after* hls.js
  // already exhausted its own internal recovery attempts, so that path is
  // deliberately left immediate. TV/mobile/desktop all hold a plain engine
  // error behind a several-second grace window before surfacing it, since
  // "many are transient — one failed segment/manifest fetch that then
  // retries successfully" (see e.g. mobile_playback_screen.dart's
  // _onEngineError) — web's native-<video> path had no such grace at all:
  // the one platform of the four that would flash the blocking error
  // overlay on a blip the others silently shrug off.
  String? _pendingFatalError;
  final _errorGrace = ErrorGrace();
  // Non-null shows _TakeoverOverlay instead of every other overlay —
  // contract "One device playing per profile", either the pre-play ABORTED
  // prompt (PlaybackPlayingElsewhere, "Guarda qui") or a mid-playback
  // take-over (_onPlaybackTakenOver, "Riprendi qui"). Never auto-dismissed
  // or retried — only the user's own tap on either button clears it.
  _TakeoverPrompt? _takeoverPrompt;
  final _stillWatching = StillWatchingGuard();

  LiveStallWatchdog? _liveWatchdog;
  // Set from the <video> element's own 'waiting'/'playing' events (wired in
  // _onVideoElementCreated) — the DOM's own signal for "stalled, fetching
  // more data" vs. actually rendering frames, mirroring PlayerEngine.
  // buffering on the other backends. Used only by the live watchdog: a live
  // stream stuck buffering forever used to never be recovered at all (see
  // LiveStallWatchdog's doc).
  bool _buffering = false;

  final _phoneLandscape = _PhoneLandscape();

  @override
  void initState() {
    super.initState();
    _stillWatching.attach();
    _phoneLandscape.enter();
    AudioController.instance.pauseForVideo();
    _resumeSeek = ResumeSeekController(
        targetSec: widget.args.seekTo, isLive: widget.args.isLive);
    // isLive skips this on purpose even for the single-device-lease
    // heartbeat's sake — see PlaybackProgress's class doc
    // ("Why every screen's 15s heartbeat still skips live streams").
    _heartbeat.start();
    // The <video> element keeps playing regardless (browsers don't pause
    // media on a backgrounded tab) — this only gates the 15s heartbeat, same
    // reasoning as desktop/mobile.
    AppLifecycleReactor.instance.state.addListener(_onLifecycle);
    if (widget.args.isLive) {
      _liveWatchdog = LiveStallWatchdog(
        isHealthy: () => mounted && _fatalError == null && !_video.paused,
        isBuffering: () => _buffering,
        onStallTier1: () {
          _video.pause();
          _video.play().toDart.catchError((_) => null);
        },
        onStallTier2: () {
          if (!mounted) return;
          _hls?.destroy();
          _hls = null;
          setState(() => _opened = false);
          context.read<PlaybackBloc>().add(InitializeVideoEvent(
                pluginId: widget.pluginId,
                mediaId: _curMediaId,
                preferredLabel: _curSourceLabel,
              ));
        },
      )..arm();
    }
    _resolveEpisodeListIfMissing();
  }

  // A Continue Watching resume carries only this episode: rebuild the list
  // around it so prev/next and auto-advance work — same shared helper as
  // the other players (playback_episode_list.dart). Every save reads _nav
  // fresh, so adopting the list is all Continue Watching needs.
  Future<void> _resolveEpisodeListIfMissing() async {
    if (widget.args.isLive ||
        _nav.episodeList.isNotEmpty ||
        _nav.parentId.isEmpty) {
      return;
    }
    final target = episodeMatchKey(_curTitle);
    try {
      final repo = getIt<MediaRepository>();
      final eps = await resolvePlaybackEpisodes(repo,
          pluginId: _nav.pluginId,
          parentId: _nav.parentId,
          target: target,
          seasonNumber: widget.args.seasonNumber,
          cancelled: () => !mounted);
      if (eps == null || !mounted || _transitioningEpisode) return;
      if (!_nav.adoptResolved(eps, currentId: _curMediaId, target: target)) {
        return;
      }
      setState(() {});
      // A resume from Continue Watching: "Lingua" can be asked for only now.
      unawaited(_loadLanguages());
      // After the list: the current season is read off the episode this just
      // landed on.
      await _resolveSeasonsIfMissing();
      final stream = widget.args.directStreamId;
      if (_curSourceLabel.isNotEmpty || stream == null || stream.isEmpty) {
        return;
      }
      final label = await inferSourceLabel(repo,
          pluginId: _nav.pluginId,
          episodeId: _nav.episodeList[_nav.episodeIndex],
          streamId: stream);
      if (mounted && label != null && _curSourceLabel.isEmpty) {
        _curSourceLabel = label;
      }
    } catch (_) {
      // best-effort — no prev/next this session
    }
  }

  // One-shot: the season list a crossing needs when the launch didn't carry
  // one (a Continue Watching resume knows only the episode and its parent —
  // see continue_watching_launch.dart), the same lookup mobile and TV do.
  // Without it the rebuilt list is the only thing the player knows and the
  // series stops dead at its last episode: no "Prossimo episodio", and a
  // crossing requested anyway (auto-advance, the next button) falls out of
  // stepToAdjacentSeason(allSeasonIds: []) as null. It also feeds
  // _cwSnapshot's knownSeasonIds, so the roll-forward knows the series has
  // more seasons than the one it landed on.
  Future<void> _resolveSeasonsIfMissing() async {
    if (_nav.allSeasonIds.isNotEmpty || _nav.parentId.isEmpty) return;
    try {
      final res = await getIt<MediaRepository>()
          .getDetails(_nav.pluginId, _nav.parentId);
      final seasons = seasonsOfDetails(res,
          currentSeasonNumber:
              numberForEpisode(_nav.seasonNumbers, _nav.episodeIndex));
      if (!mounted || seasons == null) return;
      setState(() {
        // Both lists are final fields over growable lists (EpisodeNavState's
        // constructor copies args with List.of): filled in place, because a
        // resume's args carried none.
        _nav.allSeasonIds
          ..clear()
          ..addAll(seasons.ids);
        _nav.allSeasonLabels
          ..clear()
          ..addAll(seasons.labels);
        // The season the player is in, read off the resumed episode: leaving
        // it at args' 0 would make "next" from the last episode of season 2
        // cross back to season 1.
        _nav.seasonIndex = seasons.seasonIndex;
      });
    } catch (_) {
      // ignore — no season crossing this session
    }
  }

  /// `HtmlElementView.fromTagName`'s creation callback — fires once, with the
  /// freshly created `<video>`, before it's attached to the DOM. Replaces the
  /// previous `dart:ui_web` `registerViewFactory(_viewType, (int _) =>
  /// _video)` with a `viewType` unique per screen instance (a fresh
  /// timestamp every time this screen opened): `registerViewFactory` has no
  /// unregister API at all, so that pattern permanently pinned one `<video>`
  /// element + hls.js instance + every listener below in memory, once per
  /// player open, for the entire lifetime of the browser tab — the more
  /// titles you played in one session, the more piled up, never released.
  /// `fromTagName` creates the element the normal way
  /// per `HtmlElementView` instance instead, so it can actually be collected
  /// once this screen is gone.
  ///
  /// Nothing in this State can run before this — the bloc event that
  /// eventually produces PlaybackReady is dispatched by `WebPlaybackScreen`'s
  /// own `BlocProvider.create`, which needs this widget's subtree (this
  /// `HtmlElementView`, in particular) to finish its first build first. That
  /// is enough for every event that resolves a stream over the network, but
  /// not for the direct-URL one: PlaybackReady with no I/O reaches _onReady
  /// before this fires, so _onReady parks the source in _pendingSourceUrl
  /// (see _videoReady) and it is attached here instead.
  void _onVideoElementCreated(Object element) {
    _video = element as web.HTMLVideoElement;
    _videoReady = true;
    _video
      ..autoplay = true
      ..controls = true
      ..setAttribute('playsinline', 'true')
      ..style.setProperty('width', '100%')
      ..style.setProperty('height', '100%')
      ..style.setProperty('background', 'black');
    // Catches a failure on *either* path _attachSource can take: the plain
    // `_video.src = url` assignment (no listener anywhere before this), and
    // — since hls.js ultimately still feeds this same element via MSE — a
    // fatal decode/format error hls.js's own error event (see _attachSource)
    // didn't already report as fatal. MediaError.code: 1 ABORTED, 2 NETWORK,
    // 3 DECODE, 4 SRC_NOT_SUPPORTED (spec numbering).
    _video.addEventListener(
      'error',
      ((web.Event _) {
        final err = _video.error;
        _dlog('[web player] <video> element error: '
            'code=${err?.code} message=${err?.message}');
        // Only a failure *after* the stream had already opened is "fatal" in
        // the sense of needing a retry affordance — an error racing the very
        // first open is already handled by PlaybackFailed/the loading path.
        if (!_opened || !mounted || _fatalError != null) return;
        // Held behind a grace window instead of surfacing immediately — see
        // _pendingFatalError's doc for why (this native-<video> path, unlike
        // hls.js's own `fatal` errors below, used to have none at all). Every
        // new 'error' here re-arms the window, same as the other three
        // platforms' engine-error handling: as long as failures keep
        // happening, keep waiting instead of showing a message from an
        // earlier failure once its own window happens to elapse.
        //
        // A native (non-hls.js) source doesn't expose an HTTP status to
        // MediaError, only a generic code — see profile_lease_conflict.dart.
        // A browser that happens to fold the status into `message` (some do
        // for network errors) still gets the friendly text. Unlike a plain
        // decode/network error, a lease conflict never self-recovers (the
        // lease stays elsewhere until someone explicitly takes it back), so
        // it skips the grace window entirely and goes straight to the
        // take-over prompt — no "Riprova", ever, for this one.
        if (looksLikeProfileLeaseConflict(err?.message ?? '')) {
          _onPlaybackTakenOver('');
          return;
        }
        _pendingFatalError =
            'Riproduzione interrotta (errore ${err?.code ?? '?'}).';
        _errorGrace.cancel();
        _errorGrace.arm(() {
          if (!mounted || _fatalError != null) return;
          if (!_video.paused) {
            // Recovered on its own within the window.
            _pendingFatalError = null;
            return;
          }
          if (_tryLiveFailover()) return;
          setState(() => _fatalError = _pendingFatalError);
        });
      }).toJS,
    );
    // Mirrors PlayerEngine.buffering on the other backends — see _buffering's
    // doc. 'canplay'/'playing' both signal "no longer starved for data"
    // (some browsers fire one but not the other depending on why playback
    // paused), so either clears it.
    _video.addEventListener(
      'waiting',
      ((web.Event _) {
        _buffering = true;
        Metrics.playbackTick(_videoPosition, playing: true, buffering: true);
      }).toJS,
    );
    // Seek and rebuffer times (Preferenze → "Tempi di risposta"), as the
    // engine reports them on the other players.
    _video.addEventListener(
      'seeking',
      ((web.Event _) {
        Metrics.seekBegin(_videoPosition);
        _upstream?.poke();
      }).toJS,
    );
    _video.addEventListener(
      'playing',
      ((web.Event _) => _buffering = false).toJS,
    );
    if (_PhoneLandscape.isIOS) {
      _video.addEventListener(
        'webkitbeginfullscreen',
        ((web.Event _) {
          if (mounted && !_nativeFullscreenSeen) {
            setState(() => _nativeFullscreenSeen = true);
          }
        }).toJS,
      );
      // Without a tap the request is normally refused (it needs user
      // activation): then the big button below does it. Worth trying once
      // the metadata is in — it's also what the request needs.
      _video.addEventListener(
        'loadedmetadata',
        ((web.Event _) {
          if (!_nativeFullscreenSeen) _enterNativeFullscreen();
        }).toJS,
        web.AddEventListenerOptions(once: true),
      );
    }
    _video.addEventListener(
      'canplay',
      ((web.Event _) => _buffering = false).toJS,
    );
    _video.addEventListener(
      'timeupdate',
      ((web.Event _) => _onTimeUpdate()).toJS,
    );
    // The browser's own Play on an episode held at its end: the event comes
    // before the position goes back to 0.
    _video.addEventListener(
      'play',
      ((web.Event _) {
        if (mounted && !_transitioningEpisode && _playNextFromEnd()) {
          _video.pause();
        }
      }).toJS,
    );
    // No pause on a live: the browser's controls still show the button, so
    // a pause is undone at once — whoever resumed later would be out of the
    // shared stream, behind everyone else. Not when the page is in the
    // background (the browser pauses it there), stopped on an error or
    // taken over by another device.
    _video.addEventListener(
      'pause',
      ((web.Event _) {
        if (!widget.args.isLive ||
            !mounted ||
            _fatalError != null ||
            _takeoverPrompt != null ||
            AppLifecycleReactor.instance.isBackgrounded) {
          return;
        }
        _video.play().toDart.catchError((_) => null);
      }).toJS,
    );
    // A PlaybackReady that arrived while this element did not exist yet (the
    // direct-URL path) waited here; attach what it resolved now. autoplay is
    // already on, so no play() is needed the way _onReady does it.
    final pendingUrl = _pendingSourceUrl;
    if (pendingUrl != null) {
      _pendingSourceUrl = null;
      _attachSource(pendingUrl, startPosition: _pendingSourcePosition);
      _pendingSourcePosition = null;
    }
  }

  void _syncLive() {
    if (_video.paused || _buffering) return;
    final ranges = _video.seekable;
    if (ranges.length == 0) return;
    final edge = ranges.end(ranges.length - 1);
    final behindSec = edge - _video.currentTime;
    if (behindSec.isNaN || behindSec <= 0) return;
    final step =
        _liveSync.step(Duration(milliseconds: (behindSec * 1000).round()));
    if (step.jumpTo != null) {
      _dlog('[web player] live ${behindSec.round()}s behind the edge '
          '(target ${_liveSync.target?.inSeconds}s) → jumping back');
      _video.currentTime = edge - step.jumpTo!.inMilliseconds / 1000;
    }
    if ((_video.playbackRate - step.rate).abs() > 0.001) {
      _video.playbackRate = step.rate;
    }
  }

  void _onLifecycle() {
    if (!mounted) return;
    _heartbeat.setBackgrounded(AppLifecycleReactor.instance.isBackgrounded);
  }

  /// iOS's own video player, fullscreen and in landscape by itself. Called
  /// from a tap (Flutter runs onPressed inside the pointer event, so the
  /// request still has the user activation WebKit wants) or, as an attempt,
  /// when the metadata arrives. Starts playback too: an unmuted autoplay is
  /// refused on iOS, and the same tap is what lets it play.
  void _enterNativeFullscreen() {
    final v = _video as JSObject;
    try {
      if (_video.paused) _video.play().toDart.catchError((Object _) => null);
    } catch (_) {}
    try {
      if (v.has('webkitEnterFullscreen')) {
        v.callMethod('webkitEnterFullscreen'.toJS);
      } else if (v.has('requestFullscreen')) {
        _video.requestFullscreen().toDart.catchError((Object _) => null);
      }
    } catch (_) {
      // No activation, or no metadata yet: the button stays up.
    }
  }

  @override
  void dispose() {
    _stillWatching.detach();
    _phoneLandscape.exit();
    _mediaSession.clear();
    AppLifecycleReactor.instance.state.removeListener(_onLifecycle);
    _liveSyncTimer?.cancel();
    _errorGrace.cancel();
    _resumeCoverSafetyTimer?.cancel();
    _liveWatchdog?.disarm();
    _upstream?.stop();
    _heartbeat.close(); // final save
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
    _hls?.destroy();
    _hls = null;
    // Leaving before the platform view was created (direct-URL path, or a
    // fast back-navigation): there is no element to unload, and reading
    // `late _video` here would throw and abort the rest of the teardown.
    if (_videoReady) {
      _video
        ..pause()
        ..removeAttribute('src')
        ..load();
    }
    super.dispose();
  }

  // Backstop for _onTimeUpdate's own resume-confirmation gate on
  // _videoStarted: if the resume seek/confirmation never lands (dropped
  // seek, no more 'timeupdate' events), don't leave the black cover up
  // forever. Cancelled early in _onTimeUpdate the moment _videoStarted
  // actually flips on its own.
  void _armResumeCoverSafetyTimer() {
    _resumeCoverSafetyTimer?.cancel();
    _resumeCoverSafetyTimer = Timer(kResumeCoverSafetyTimeout, () {
      if (mounted && !_videoStarted) setState(() => _videoStarted = true);
    });
  }

  // "Lingua": the language versions of what's playing (see
  // playerLanguageOptions) — hidden, as on the other players, when the
  // stream itself carries several audio tracks ("Tracce" switches those).
  final _languages = PlayerLanguages();
  List<StreamSource> get _langSources => _languages.sources;
  String? get _langFor => _languages.loadedFor;
  String get _langItem =>
      PlayerLanguages.itemOf(_curMediaId, _nav.episodeList, _nav.episodeIndex);

  Future<void> _loadLanguages() async {
    if (widget.args.isLive) return;
    if (await _languages.load(widget.args.epPluginId, _langItem,
            playing: _nav.episodeList.isEmpty ? _curStreamId : null) &&
        mounted) {
      setState(() {});
    }
  }

  List<StreamSource> get _languageOptions => widget.args.isLive ||
          (widget.args.directUrl ?? '').isNotEmpty ||
          _langFor != _langItem
      ? const []
      : playerLanguageOptions(_langSources, audioTracks: _audioTracks.length);

  /// Same title, same position, other language version.
  void _switchLanguage(StreamSource src) {
    if (src.label == _curSourceLabel) return;
    final t = _video.currentTime;
    final at = t.isFinite && t > 0 ? t.toInt() : 0;
    // Same hand-off as _openEpisode: until the new version reports ready,
    // suppress the position ticks and the heartbeat save, and stop the
    // outgoing <video> — otherwise a 'timeupdate' from the stream being left
    // fires against a _curStreamId that has already flipped (see
    // _transitioningEpisode's doc). [_onReady] clears the flag.
    _transitioningEpisode = true;
    _video.pause();
    _curSourceLabel = src.label;
    _curStreamId = src.id;
    SourceMemory.remember(
        widget.args.epPluginId, widget.args.parentId, src.label);
    _resumeSeek = ResumeSeekController(targetSec: at, isLive: false);
    setState(() {
      _opened = false;
      _videoStarted = false;
    });
    context.read<PlaybackBloc>().add(SelectStreamEvent(
          pluginId: widget.args.epPluginId,
          streamId: src.id,
          startPositionSec: resolveStartPositionSec(isLive: false, seekTo: at),
        ));
  }

  void _onReady(PlaybackReady s) {
    if (_opened) return;
    _opened = true;
    if (s.streamId.isNotEmpty) _curStreamId = s.streamId;
    if (s.sourceLabel.isNotEmpty) _curSourceLabel = s.sourceLabel;
    unawaited(_loadLanguages());
    // The new stream is confirmed resolved and about to attach — the
    // transition started by _openEpisode is over, heartbeat/dispose saves
    // are safe again (against the new episode's own state, from here on).
    _transitioningEpisode = false;
    // Fires for both the very first stream and every subsequent episode
    // (see _openEpisode, which dispatches InitializeVideoEvent and resets
    // _opened) — so skip markers refresh per-episode for free.
    setState(() {
      _skipIntervals = parseSkipTimes(s.extra['skip_times']);
      _activeSkip = null;
      _skipDismissed = false;
      _skipLeft = null;
    });
    _armResumeCoverSafetyTimer();
    if (_videoReady) {
      _attachSource(s.resolvedUrl,
          startPosition: _resumeSeek.pendingStartPosition);
    } else {
      // The <video> does not exist yet — see _videoReady.
      _pendingSourceUrl = s.resolvedUrl;
      _pendingSourcePosition = _resumeSeek.pendingStartPosition;
    }
    if (!widget.args.isLive) _markOpened();
    // The resume-seek retry loop (_onTimeUpdate) handles the launch-time
    // resume position itself — _resumeSeek is only ever constructed with a
    // non-zero targetSec for the very first episode opened (see initState/
    // _openEpisode), so a later episode/season naturally starts at 0. Skipped
    // when the element is not there yet: autoplay covers that case.
    if (_videoReady) _video.play().toDart.catchError((_) => null);
  }

  void _retryFatal() {
    _errorGrace.cancel();
    _pendingFatalError = null;
    setState(() {
      _fatalError = null;
      _opened = false;
    });
    // Same "only applies to the title the screen was opened with" guard as
    // mobile/desktop/TV's retry — see PlaybackArgs.directUrl's doc.
    final sameTitle = _curMediaId == widget.mediaId;
    final directUrl = sameTitle ? widget.args.directUrl : null;
    if (directUrl != null && directUrl.isNotEmpty) {
      context.read<PlaybackBloc>().add(UseDirectUrlEvent(
          url: directUrl,
          httpHeaders: widget.args.directUrlHeaders,
          format: widget.args.directUrlFormat));
      return;
    }
    context.read<PlaybackBloc>().add(InitializeVideoEvent(
          pluginId: widget.pluginId,
          mediaId: _curMediaId,
          preferredLabel: _curSourceLabel,
          startPositionSec: sameTitle
              ? resolveStartPositionSec(
                  isLive: widget.args.isLive, seekTo: widget.args.seekTo)
              : 0,
        ));
  }

  /// Live: the node failed for good — move to the next one (the caller
  /// then shows no error). True when it did.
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
    _errorGrace.cancel();
    final i = widget.args.liveSources.indexOf(next);
    if (i >= 0 && i < widget.args.liveSourceLabels.length) {
      _curSourceLabel = widget.args.liveSourceLabels[i];
    }
    setState(() {
      _fatalError = null;
      _pendingFatalError = null;
      _opened = false;
      _videoStarted = false;
    });
    context.read<PlaybackBloc>().add(SelectStreamEvent(
          pluginId: widget.args.livePluginId.isNotEmpty
              ? widget.args.livePluginId
              : widget.pluginId,
          streamId: next,
        ));
    return true;
  }

  Duration get _videoDuration {
    final d = _video.duration;
    return d.isFinite && d > 0
        ? Duration(milliseconds: (d * 1000).round())
        : Duration.zero;
  }

  Duration get _videoPosition {
    final t = _video.currentTime;
    return t.isFinite && t > 0
        ? Duration(milliseconds: (t * 1000).round())
        : Duration.zero;
  }

  void _onTimeUpdate() {
    if (!mounted) return;
    Metrics.playbackTick(_videoPosition,
        playing: !_video.paused, buffering: false);
    _liveWatchdog?.recordProgress();
    _liveFailover?.playing();
    if (widget.args.isLive) {
      // No resume concept for live (ResumeSeekController.isDone is trivially
      // true) — the cover only ever waits on the first real frame here.
      if (!_videoStarted && _video.currentTime > 0) {
        _resumeCoverSafetyTimer?.cancel();
        Metrics.playFirstFrame();
        SourceMemory.remember(
            widget.args.epPluginId, widget.args.parentId, _curSourceLabel);
        _startedOnce = true;
        setState(() => _videoStarted = true);
      }
      return;
    }
    // Belt-and-suspenders alongside the _video.pause() in _openEpisode: a
    // 'timeupdate' already queued before pause() takes effect must not run
    // _maybeClearProgress against the outgoing episode's position while
    // _curMediaId/_nav already point at the incoming one.
    if (_transitioningEpisode) return;

    final posSeconds = _video.currentTime;
    final durSeconds = _video.duration;
    if (posSeconds.isNaN || !durSeconds.isFinite || durSeconds <= 0) return;
    final pos = Duration(milliseconds: (posSeconds * 1000).round());
    final dur = Duration(milliseconds: (durSeconds * 1000).round());

    // Resume-seek retry loop — see ResumeSeekController (shared with mobile/
    // desktop/TV). Needed on web too: a seek issued right after open() on
    // an HLS stream is sometimes dropped (first segments/playlist not
    // ready yet), so without a confirm-and-retry loop it would just accept
    // whatever position that landed on instead.
    _resumeSeek.onPosition(
        pos, (target) => _video.currentTime = target.inSeconds.toDouble());

    // Primo frame — gated on the resume seek being done (confirmed landed,
    // or never applicable), same reasoning as TV/mobile/desktop's own
    // equivalent: without this, the very first tick after attaching the
    // source (often still ~0 while the resume seek above is in flight)
    // would flip this immediately, flashing frame 0 before the seek jumps
    // forward. _resumeCoverSafetyTimer is the backstop if the resume seek
    // itself never lands.
    if (!_videoStarted && pos > Duration.zero && _resumeSeek.isDone) {
      _resumeCoverSafetyTimer?.cancel();
      Metrics.playFirstFrame();
      SourceMemory.remember(
          widget.args.epPluginId, widget.args.parentId, _curSourceLabel);
      _startedOnce = true;
      setState(() => _videoStarted = true);
    }

    final active = activeSkipInterval(_skipIntervals, pos);
    final auto = _autoSkipRuns(pos)
        ? _autoplay.skip.tick(pos, active, _autoplay.skipIntroSec)
        : AutoSkipTick(left: active == null ? null : _skipLeft);
    if (auto.seekTo != null) {
      _video.currentTime = auto.seekTo!.inMilliseconds / 1000;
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

    _cw.maybeClear(
        position: pos, duration: dur, prefetched: _prefetcher.cached);

    if (durSeconds <= kMinDurationForEndOfEpisodeLogicSec) return;

    // Warm the next episode once we're most of the way through this one —
    // same-season only, same kPrefetchThreshold as the other 3 platforms
    // (episode_prefetch.dart).
    _prefetcher.maybeStartInSeason(
      position: pos,
      duration: dur,
      episodeList: _nav.episodeList,
      episodeTitles: _nav.episodeTitles,
      episodeIndex: _nav.episodeIndex,
      currentSourceLabel: _curSourceLabel,
    );

    if (!_nav.hasNext) return;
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
      _video.pause();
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
      _videoStarted &&
      _resumeSeek.isDone &&
      !_transitioningEpisode &&
      !_resolvingEpisode &&
      _fatalError == null &&
      _takeoverPrompt == null &&
      !_video.paused &&
      !_buffering;

  bool get _skipShown =>
      _activeSkip != null &&
      !_skipDismissed &&
      // The countdown banner already offers "Vai subito".
      !(_activeSkip!.type == SkipType.ed && _nextEpisodeSecs != null) &&
      // «Subito» is about to skip it: no button for a moment.
      !(!_video.paused &&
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

  // Play on an episode held at its end («Mai da solo») goes on to the next
  // one: it would start over.
  bool _playNextFromEnd() {
    if (!_nav.hasNext || !_autoplay.heldAtEnd(_videoPosition, _videoDuration)) {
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
    _video.pause();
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

  // ── episode navigation ────────────────────────────────────────────────

  Future<void> _goToNextEpisode() async {
    if (_resolvingEpisode || !_nav.hasNext) return;
    setState(() {
      _resolvingEpisode = true;
      _nextEpisodeSecs = null;
    });
    try {
      final target = await _nav.resolveNext(getIt<MediaRepository>());
      if (target == null) {
        // The next season holds no episodes (specials, a directory the plugin
        // never filled): the TV player says so — say it here too, instead of a
        // spinner that switches off with nothing happening.
        if (mounted) {
          setState(() {
            _resolvingEpisode = false;
            _fatalError = 'Fine della serie: nessun episodio successivo';
          });
        }
        return;
      }
      _openEpisode(target);
    } catch (_) {
      if (mounted) {
        setState(() {
          _resolvingEpisode = false;
          _fatalError = 'Impossibile cambiare episodio.';
        });
      }
    }
  }

  Future<void> _goToPreviousEpisode() async {
    if (_resolvingEpisode || !_nav.hasPrevious) return;
    setState(() {
      _resolvingEpisode = true;
      _nextEpisodeSecs = null;
    });
    try {
      final target = await _nav.resolvePrevious(getIt<MediaRepository>());
      if (target == null) {
        if (mounted) setState(() => _resolvingEpisode = false);
        return;
      }
      _openEpisode(target);
    } catch (_) {
      if (mounted) {
        setState(() {
          _resolvingEpisode = false;
          _fatalError = 'Impossibile cambiare episodio.';
        });
      }
    }
  }

  /// Warm path: if [EpisodePrefetcher] already resolved this exact episode in
  /// the background (see _onTimeUpdate), skip PlaybackBloc/InitializeVideoEvent
  /// entirely and attach the cached URL directly — same shortcut mobile/
  /// desktop/TV take. Otherwise falls through to the cold path (dispatch
  /// InitializeVideoEvent, same as the initial load); [_onReady] handles the
  /// actual `_attachSource` once PlaybackReady arrives for that path.
  void _openEpisode(EpisodeNavTarget target) {
    if (!mounted) return;
    // Final save for the episode being left, using _curMediaId/the video's
    // current position exactly as they still are — must run before anything
    // below changes them. _saveProgress no-ops on its own if there's nothing
    // meaningful to save (isLive/_progressCleared), so this is always safe
    // to call unconditionally here.
    _saveProgress();
    // From here until the new stream attaches, suppress the heartbeat/
    // dispose save entirely (see _transitioningEpisode's doc). Pausing the
    // outgoing <video> too — previously it kept playing the old stream until
    // the new src/hls.js got attached, which is what let a 'timeupdate' fire
    // against stale content after _curMediaId had already flipped.
    _transitioningEpisode = true;
    _video.pause();
    _hls?.destroy();
    _hls = null;

    final prefetched = _prefetcher.cached;
    if (prefetched != null && prefetched.mediaId == target.mediaId) {
      _prefetcher.clear();
      setState(() {
        _curMediaId = target.mediaId;
        _curStreamId =
            prefetched.streamId.isNotEmpty ? prefetched.streamId : null;
        _curTitle = prefetched.title?.isNotEmpty == true
            ? prefetched.title!
            : (target.title.isNotEmpty ? target.title : _curTitle);
        _curSourceLabel = prefetched.sourceLabel;
        _curRating = prefetched.rating;
        _curYear = prefetched.year;
        _skipIntervals = parseSkipTimes(prefetched.skipTimesJson);
        _activeSkip = null;
        _skipDismissed = false;
        _skipLeft = null;
        _autoplay.newEpisode();
        _opened = true;
        _videoStarted = false;
        _resolvingEpisode = false;
        _autoAdvanced = false;
        _nextEpisodeDismissed = false;
        _cw.resetCleared();
        _fatalError = null;
      });
      _resumeSeek =
          ResumeSeekController(targetSec: 0, isLive: widget.args.isLive);
      _armResumeCoverSafetyTimer();
      _attachSource(prefetched.resolvedUrl,
          startPosition: _resumeSeek.pendingStartPosition);
      _markOpened();
      _transitioningEpisode = false;
      _video.play().toDart.catchError((_) => null);
      return;
    }
    _prefetcher.clear();

    setState(() {
      _curMediaId = target.mediaId;
      _curStreamId = null; // learnt again from PlaybackReady
      _curTitle = target.title.isNotEmpty ? target.title : _curTitle;
      _skipIntervals = const [];
      _activeSkip = null;
      _skipDismissed = false;
      _skipLeft = null;
      _autoplay.newEpisode();
      _opened = false;
      _videoStarted = false;
      _resolvingEpisode = false;
      _autoAdvanced = false;
      _nextEpisodeDismissed = false;
      _cw.resetCleared();
      _fatalError = null;
    });
    _resumeSeek =
        ResumeSeekController(targetSec: 0, isLive: widget.args.isLive);
    // Best-effort per-episode rating/year refresh, fired off in the
    // background rather than awaited — must not delay the stream resolve
    // dispatched right below.
    _refreshEpisodeMeta(target.mediaId);
    context.read<PlaybackBloc>().add(InitializeVideoEvent(
          pluginId: widget.pluginId,
          mediaId: target.mediaId,
          preferredLabel: _curSourceLabel,
        ));
  }

  /// Cold-path counterpart to the warm path's `prefetched.rating`/`.year` —
  /// mobile/desktop/TV all get this from the same getDetails() call that
  /// resolves the stream itself; web's cold path goes through PlaybackBloc
  /// instead (which never fetches episode details), so this is a separate
  /// fire-and-forget fetch. Guarded against a stale result landing after the
  /// user has already moved on to yet another episode.
  Future<void> _refreshEpisodeMeta(String mediaId) async {
    try {
      final details = await getIt<MediaRepository>()
          .getDetails(widget.pluginId, mediaId)
          .timeout(kPrefetchGetDetailsTimeout);
      if (!mounted || _curMediaId != mediaId) return;
      final ep = details.hasEpisode() ? details.episode : null;
      setState(() {
        _curRating = (ep != null && ep.vote > 0) ? ep.vote : null;
        _curYear = details.item.year > 0 ? details.item.year : null;
      });
    } catch (_) {
      // Best-effort only — _saveProgress/_markOpened/_maybeClearProgress all
      // fall back to widget.args.rating/.year when this hasn't landed yet.
    }
  }

  /// Picks how to feed the URL to the element:
  ///  * progressive (mp4/webm/…) or HLS the browser plays natively → `src`;
  ///  * HLS in a browser without native support → hls.js (if bundled).
  ///
  /// [startPosition]: open already at this position (mycelium contract
  /// "Resume from Continue Watching") instead of decoding frame 0 and
  /// jumping on the first 'timeupdate' — see PlayerEngine.open's own doc,
  /// which this mirrors for the one platform with no PlayerEngine to carry
  /// it. hls.js gets it as a constructor option (its own supported hook,
  /// applied before it loads a single segment); the native/`src` path has no
  /// such hook, so this sets `<video>.currentTime` itself once metadata is
  /// available — one-shot ({once: true}), so it can never fire again for a
  /// later source. _resumeSeek remains the safety net either way if this
  /// doesn't land (dropped by hls.js, or the metadata event races the seek).
  void _updateMediaSession() {
    final episodic = !widget.args.isLive && widget.args.episodeList.isNotEmpty;
    _mediaSession.update(
      title: _curTitle.isNotEmpty ? _curTitle : widget.args.showTitle,
      subtitle: _curTitle.isNotEmpty ? widget.args.subtitle : '',
      artworkUrl: _currentEpisodePoster(),
      onPlay: () {
        if (!_playNextFromEnd()) {
          _video.play().toDart.catchError((_) => null);
        }
      },
      // No pause on a live (see the 'pause' listener). A no-op, not null:
      // without a handler the browser pauses the <video> itself.
      onPause: widget.args.isLive ? () {} : () => _video.pause(),
      onSeekBy: widget.args.isLive
          ? null
          : (s) => _video.currentTime = _video.currentTime + s,
      // Both no-ops at the ends of the list (their own guards).
      onNext: episodic ? _goToNextEpisode : null,
      onPrevious: episodic ? _goToPreviousEpisode : null,
    );
  }

  static String _trackLabel(_HlsMediaTrack t, int i) {
    final lang = (t.lang ?? '').trim();
    final name = (t.name ?? '').trim();
    final parts = [
      if (lang.isNotEmpty) lang.toUpperCase(),
      if (name.isNotEmpty && name.toLowerCase() != lang.toLowerCase()) name,
    ];
    return parts.isEmpty ? 'Traccia ${i + 1}' : parts.join(' · ');
  }

  List<MediaTrack> _tracksOf(JSArray<_HlsMediaTrack> list) {
    final l = list.toDart;
    return [
      for (var i = 0; i < l.length; i++)
        MediaTrack(
            id: '$i',
            label: _trackLabel(l[i], i),
            raw: i,
            language: l[i].lang ?? '',
            forced: l[i].forced ?? false)
    ];
  }

  void _refreshTracks(_Hls h) {
    if (!mounted || !identical(h, _hls)) return;
    try {
      final audio = _tracksOf(h.audioTracks);
      final subs = _tracksOf(h.subtitleTracks);
      final ai = h.audioTrack;
      setState(() {
        _audioTracks = audio;
        _subTracks = subs;
        _audioIdx = ai;
        _subIdx = h.subtitleTrack;
      });
      final active = ai >= 0 && ai < audio.length ? audio[ai] : null;
      final want = _audioPref.pick(audio, active);
      if (want != null) h.audioTrack = want.raw as int;
      // Forced subtitles of the language heard (forced_subtitles.dart).
      final si = h.subtitleTrack;
      final d = _forcedSubs.decide(
        subs: subs,
        activeSub: si >= 0 && si < subs.length ? subs[si] : null,
        activeAudio: want ?? active,
        sourceLabel: _curSourceLabel,
      );
      if (d != null) _showSubtitle((d.track?.raw as int?) ?? -1);
    } catch (_) {
      // An hls.js without these fields: no menu.
    }
  }

  void _selectAudio(MediaTrack t) {
    final h = _hls;
    if (h == null) return;
    h.audioTrack = t.raw as int;
    _audioPref.remember(t.label);
    setState(() => _audioIdx = t.raw as int);
  }

  void _selectSubtitle(int index) {
    _forcedSubs.userPicked();
    _showSubtitle(index);
  }

  void _showSubtitle(int index) {
    final h = _hls;
    if (h == null) return;
    h.subtitleDisplay = index >= 0;
    h.subtitleTrack = index;
    setState(() => _subIdx = index);
  }

  // User-chosen speed (playback_speed.dart): kept across episode switches
  // of this session. A new src resets playbackRate to defaultPlaybackRate,
  // hence both. Live stays at 1 — _syncLive drives the rate there.
  double _speed = 1.0;

  void _setSpeed(double v) {
    setState(() => _speed = v);
    _video.defaultPlaybackRate = v;
    _video.playbackRate = v;
  }

  // Bumped by every _attachSource — see the 'loadedmetadata' listener there.
  int _attachGen = 0;

  // Real upstream speed (mycelium contract): caps hls.js's automatic
  // quality, which otherwise measures the LAN (the proxy's warm cache) and
  // climbs to the top variant. There's no manual quality on the web.
  UpstreamSpeedMonitor? _upstream;

  void _startUpstream(String url, _Hls h) {
    _upstream?.stop();
    _upstream = UpstreamSpeedMonitor.forStream(url,
        active: () => mounted && !_video.paused,
        onMaxHeight: (maxHeight) {
          if (!mounted || !identical(h, _hls)) return;
          try {
            final levels = h.levels.toDart;
            var idx = -1;
            if (maxHeight > 0) {
              var best = -1, bestH = -1, lowest = -1, lowestH = 1 << 30;
              for (var i = 0; i < levels.length; i++) {
                final lh = levels[i].height ?? 0;
                if (lh <= 0) continue;
                if (lh <= maxHeight && lh >= bestH) {
                  best = i;
                  bestH = lh;
                }
                if (lh < lowestH) {
                  lowest = i;
                  lowestH = lh;
                }
              }
              idx = best >= 0 ? best : lowest;
            }
            h.autoLevelCapping = idx;
          } catch (_) {
            // An hls.js without these fields: no cap, as before.
          }
        });
    _upstream?.start();
  }

  void _attachSource(String url, {Duration? startPosition}) {
    final gen = ++_attachGen;
    _liveSyncTimer?.cancel();
    final rate = widget.args.isLive ? 1.0 : _speed;
    _video.defaultPlaybackRate = rate;
    _video.playbackRate = rate;
    _updateMediaSession();
    // A new stream: its own tracks, and the audio preference applies again.
    _audioPref.reset();
    _forcedSubs.reset();
    _audioTracks = const [];
    _subTracks = const [];
    _audioIdx = -1;
    _subIdx = -1;
    final looksHls = url.toLowerCase().contains('.m3u8');
    // canPlayType returns "" (no), "maybe", or "probably" per spec — only
    // Safari genuinely plays HLS natively and returns "probably" for it.
    // Chromium (so Brave/Chrome/Edge too) has no native HLS decoder at all
    // but, because "application/vnd.apple.mpegurl" is a generic-enough MIME
    // string, sometimes hedges with "maybe" rather than committing to "" —
    // checking .isNotEmpty treated that hedge as "yes, native", skipped
    // hls.js entirely, and left the browser to fail outright on its own
    // (confirmed on Brave: `<video> element error: code=4`
    // MEDIA_ERR_SRC_NOT_SUPPORTED — the exact playlist played back fine in
    // VLC seconds later, so this was never a server-side/playlist problem).
    // Chrome on Android, though, *does* answer "probably" (it has its own
    // HLS player), and that player fails the same streams Tizen's did — a
    // separate audio rendition, AES-128 segments: black video. So native
    // HLS only on Apple's WebKit (Safari, every iOS browser, the iOS PWA),
    // where it's the reference player and MSE may not even exist;
    // everywhere else hls.js whenever it can run.
    final nativeHls = _isAppleWebKit &&
        _video.canPlayType('application/vnd.apple.mpegurl') == 'probably';
    // The actual branch decision — without this there's no way to tell
    // "hls.js never got a chance to run" (wrong looksHls, or nativeHls true
    // so the browser's own HLS support was trusted instead) apart from the
    // absence of every hls.js log line, which is exactly the ambiguity a
    // stream that silently never plays on web produces: PlaybackReady
    // fires, nothing after it, no hls.js event ever prints — this line is
    // what settles it immediately.
    _dlog('[web player] attachSource: looksHls=$looksHls '
        'nativeHls=$nativeHls hlsUsable=$_hlsUsable url=$url');
    if (looksHls && !nativeHls && _hlsUsable) {
      try {
        _hls?.destroy();
        final settings = getIt<SettingsRepository>();
        final reserve = widget.args.isLive
            ? settings.getLiveBufferSec()
            : settings.getVodBufferSec();
        final buf = hlsJsBuffer(reserve);
        _dlog('[web player] buffer reserve ${reserve}s → '
            'maxBufferLength=${buf.maxBufferLength}s '
            'maxMaxBufferLength=${buf.maxMaxBufferLength}s');
        final config = (startPosition != null && startPosition > Duration.zero)
            ? _HlsConfig(
                startPosition: startPosition.inSeconds.toDouble(),
                maxBufferLength: buf.maxBufferLength,
                maxMaxBufferLength: buf.maxMaxBufferLength)
            : _HlsConfig(
                maxBufferLength: buf.maxBufferLength,
                maxMaxBufferLength: buf.maxMaxBufferLength);
        if (widget.args.isLive) {
          config
            ..liveSyncDurationCount = 3
            ..maxLiveSyncPlaybackRate = 1.05
            ..liveMaxLatencyDurationCount = 7;
        }
        final h = _Hls(config);
        // Registered before loadSource/attachMedia so an error on the very
        // first manifest fetch can't fire before this is wired up. hls.js
        // otherwise fails a lot of this silently from Dart's side — no
        // exception crosses the JS/Dart boundary, so without this listener
        // a manifest parse failure, a blocked/rejected request, or a fatal
        // media error all look identical to "nothing happens": the <video>
        // just sits on its own idle grey chrome forever. This is what's
        // needed to actually see it.
        h.on(
            _hlsErrorEvent,
            ((JSAny? _, _HlsErrorData data) {
              final resp = data.response;
              _dlog('[web player] hls.js error: type=${data.type} '
                  'details=${data.details} fatal=${data.fatal ?? false}'
                  '${resp == null ? '' : ' httpStatus=${resp.code} body=${resp.text}'}'
                  ' url=$url');
              // An error from an instance an earlier _attachSource already
              // replaced (episode switch, live failover, a language switch
              // onto another source) belongs to a stream that is no longer
              // playing — the same identical() guard _refreshTracks and the
              // upstream monitor's callback use. Without it a fatal error
              // arriving late from the old instance would drop its error page
              // over the playback that is running now.
              if (!identical(h, _hls)) return;
              // Same "only after the stream had already opened" reasoning as
              // the <video> 'error' listener above — a fatal error hls.js
              // itself gave up recovering from, at a point where the user
              // was already watching, needs a retry affordance (audit A3).
              if ((data.fatal ?? false) &&
                  _opened &&
                  mounted &&
                  _fatalError == null &&
                  _takeoverPrompt == null) {
                // hls.js exposes the real HTTP status on network errors
                // (unlike the plain <video> 'error' listener above) — an
                // exact 409 check, not the substring heuristic
                // profile_lease_conflict.dart falls back to elsewhere. Straight
                // to the take-over prompt, no grace window, no auto-retry —
                // this never self-recovers on its own.
                if (resp?.code == 409) {
                  _onPlaybackTakenOver('');
                  return;
                }
                // A node hls.js gave up on is the live failover's job, not
                // the error page's — same move as the native <video> 'error'
                // listener above. Nothing left to fail over to (single node,
                // or every node already tried) falls through to the overlay.
                if (_tryLiveFailover()) return;
                setState(() => _fatalError =
                    'Riproduzione interrotta (${_hlsFatalMessage(data)}).');
              }
            }).toJS);
        // How many renditions hls.js actually extracted from the master —
        // if this never fires, or fires with 0 levels, the manifest parse
        // itself is the failure point, not anything past it.
        h.on(
            _hlsManifestParsedEvent,
            ((JSAny? _, _HlsManifestParsedData data) {
              _dlog('[web player] hls.js manifest parsed: '
                  '${data.levels?.length ?? 0} level(s) url=$url');
            }).toJS);
        // If parsing found levels but none of these ever fire, hls.js
        // decided not to load anything — a level/autoStartLoad config
        // issue, not a network or parse failure.
        for (final evt in _hlsTraceEvents) {
          h.on(
              evt,
              ((JSAny? _, JSAny? __) {
                _dlog('[web player] hls.js event: $evt url=$url');
              }).toJS);
        }
        for (final evt in _hlsTrackEvents) {
          h.on(evt, ((JSAny? _, JSAny? __) => _refreshTracks(h)).toJS);
        }
        h.loadSource(url);
        h.attachMedia(_video);
        _hls = h;
        _startUpstream(url, h);
        return;
      } catch (_) {
        // fall through to a plain src assignment
      }
    }
    // An hls.js instance left from the previous stream (an HLS episode, then
    // an MP4/MKV one, or a language switch onto a progressive source) would
    // stay attached: replacing its MediaSource below makes it raise a fatal
    // media error, i.e. "Riproduzione interrotta" on a stream that's fine.
    _hls?.destroy();
    _hls = null;
    _upstream?.stop();
    _upstream = null;
    _video.src = url;
    if (widget.args.isLive) {
      _liveSync.reset();
      _liveSyncTimer = Timer.periodic(LiveSync.checkEvery, (_) => _syncLive());
    }
    if (startPosition != null && startPosition > Duration.zero) {
      // Only for this source: a listener still pending when the next one
      // attaches (episode switch before metadata) must not seek that one.
      _video.addEventListener(
        'loadedmetadata',
        ((web.Event _) {
          if (gen == _attachGen) {
            _video.currentTime = startPosition.inSeconds.toDouble();
          }
        }).toJS,
        web.AddEventListenerOptions(once: true),
      );
    }
  }

  Future<void> _saveProgress() async {
    // _transitioningEpisode: mid episode-switch, _cwId may already point at
    // the new episode while _video's position is still the old one's (or
    // vice versa, right as the new source attaches) — nothing reliable to
    // save until _onReady clears this. The one call that must go through
    // regardless (the final save for the outgoing episode, fired from
    // _openEpisode) runs before this flag is set, so it's unaffected.
    // Live and an already-closed row are the tracker's own no-ops. No
    // <video> yet (PlaybackReady before the platform view, or leaving right
    // away): there is no position to save.
    if (_transitioningEpisode || !_videoReady) return;
    final pos = _video.currentTime;
    final dur = _video.duration;
    if (pos.isNaN) return;
    await _cw.save(
      position: Duration(seconds: pos.toInt()),
      duration: dur.isFinite ? Duration(seconds: dur.toInt()) : Duration.zero,
    );
  }

  /// Writes a continue-watching row the instant the stream opens, at the
  /// resume *target* (the resume seek is still in flight). Runs again for
  /// every episode change (see _onReady), each time with the now-current
  /// _cwId.
  Future<void> _markOpened() =>
      _cw.markStarted(position: Duration(seconds: _resumeSeek.targetSec));

  /// What Continue Watching stores for the item playing right now.
  // ── Info panel ((i) button): what is playing, the video going on beside.
  PlayerInfo? _info;
  Future<PlayerInfo>? _infoDetails;

  void _openInfo() {
    final s = _cwSnapshot();
    final a = widget.args;
    final base = playerInfoBase(
      title: _curTitle,
      showTitle: a.showTitle,
      seasonNumber: s.seasonNumber,
      episodeNumber: s.episodeNumber,
      year: s.year,
      rating: s.rating,
      durationSeconds: a.durationSeconds,
      genres: a.genres,
      plot: a.plot,
      isLive: a.isLive,
      numbering: EpisodeNumberings.of(s.pluginId, s.parentId),
    );
    final idx = _nav.episodeIndex;
    final live = a.isLive && a.liveMediaId.isNotEmpty;
    setState(() {
      _info = base;
      _infoDetails = loadPlayerInfo(getIt<MediaRepository>(), base,
          pluginId:
              live && a.livePluginId.isNotEmpty ? a.livePluginId : a.epPluginId,
          itemId: live
              ? a.liveMediaId
              : (idx >= 0 && idx < _nav.episodeList.length)
                  ? _nav.episodeList[idx]
                  : _curMediaId,
          seriesId: a.parentId);
    });
  }

  void _closeInfo() => setState(() => _info = null);

  CwSnapshot _cwSnapshot() {
    final a = widget.args;
    return CwSnapshot(
      pluginId: a.epPluginId,
      cwId: _cwId,
      // The series' own stable id, never the season-folder id
      // EpisodeNavState rewrites into _nav.parentId while browsing across a
      // season boundary (see EpisodeNavState._resolveAt) — using that left a
      // stale sibling Continue Watching card behind on a season crossing,
      // since mycelium's per-series cleanup in UpsertProgress is keyed on
      // parent_id.
      parentId: a.parentId,
      title: _curTitle,
      showTitle: a.showTitle,
      poster: _currentEpisodePoster(),
      // _curRating/_curYear: per-episode metadata refreshed by
      // _refreshEpisodeMeta on every episode switch (warm or cold) — a.rating/
      // a.year are just the launch-time episode's. Falls back to them only
      // until the refresh lands.
      rating: _curRating ?? a.rating,
      genres: a.genres,
      plot: a.plot,
      year: _curYear ?? a.year,
      episodeList: _nav.episodeList,
      episodeIndex: _nav.episodeIndex,
      episodeTitles: _nav.episodeTitles,
      episodeThumbs: _nav.episodeThumbs,
      seasonNumbers: _nav.seasonNumbers,
      episodeNumbers: _nav.episodeNumbers,
      knownSeasonIds: _nav.allSeasonIds,
      sourceLabel: _curSourceLabel,
      seriesPoster: _nav.seriesPoster,
      seriesCoverUrl: _nav.seriesCoverUrl,
      fallbackPoster: a.poster,
    );
  }

  // Contract "One device playing per profile": another device took over.
  // Learned either via an HTTP 409 (the native <video> 'error' listener or
  // hls.js's own error event, both in _onVideoElementCreated/_attachSource)
  // or via playback_elsewhere on this device's own next UpdateProgress
  // (_checkElsewhere, every 15s heartbeat). No automatic retry/watchdog/
  // take-back, ever — only the user's own explicit "Riprendi qui" gets
  // playback back on this device.
  void _onPlaybackTakenOver(String playingOn) {
    if (!mounted || _takeoverPrompt != null) return;
    _errorGrace.cancel();
    _pendingFatalError = null;
    _liveWatchdog?.disarm();
    // Gated like every other dereference in this State: playback_elsewhere
    // can be learned from a write that lands before the <video> platform
    // view exists (see _videoReady), and the prompt must reach the screen
    // anyway — with no element there is nothing to pause and no position.
    final resumePos = _videoReady ? _video.currentTime.toInt() : 0;
    if (_videoReady) _video.pause();
    // Best-effort — records exactly where this device stopped (mainly
    // matters for the 409 path, which never got to save anything; the
    // playback_elsewhere path already saved this same position as part of
    // the very heartbeat that revealed it).
    _saveProgress();
    setState(() {
      _fatalError = null;
      _takeoverPrompt = _TakeoverPrompt(
        message: playingOn.isNotEmpty
            ? 'Riproduzione spostata su «$playingOn».'
            : 'Questo profilo è ora in riproduzione su un altro dispositivo.',
        actionLabel: 'Riprendi qui',
        backLabel: 'Esci',
        onAction: () {
          _cw.rearmElsewhere(); // a fresh attempt can trip it again
          // Re-armed to resume-seek at resumePos instead of wherever
          // _resumeSeek's own target already landed/confirmed long ago —
          // same reasoning as an episode switch's own rebuild, just with
          // this position instead of 0.
          _resumeSeek = ResumeSeekController(
              targetSec: resumePos, isLive: widget.args.isLive);
          setState(() {
            _takeoverPrompt = null;
            _opened = false;
            _videoStarted = false;
          });
          _armResumeCoverSafetyTimer();
          context.read<PlaybackBloc>().add(InitializeVideoEvent(
                pluginId: widget.args.epPluginId,
                mediaId: _curMediaId,
                preferredLabel: _curSourceLabel,
                startPositionSec: resolveStartPositionSec(
                    isLive: widget.args.isLive, seekTo: resumePos),
                takeOver: true,
              ));
        },
      );
    });
  }

  /// This episode's Continue Watching cover — see episode_poster.dart's doc
  /// comment for the bug this replaces (the cover used to stay stuck on
  /// whichever episode the session started on).
  String _currentEpisodePoster() => posterForEpisode(
        episodeThumbs: _nav.episodeThumbs,
        index: _nav.episodeIndex,
        seriesCoverUrl: _nav.seriesCoverUrl,
        seriesPoster: _nav.seriesPoster,
        fallback: widget.args.poster,
      );

  void _exit() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/home');
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.args.subtitle.isNotEmpty
        ? '${widget.args.subtitle}  ·  $_curTitle'
        : _curTitle;
    final page = Scaffold(
      backgroundColor: Colors.black,
      body: BlocListener<PlaybackBloc, PlaybackState>(
        listener: (context, s) {
          if (s is PlaybackReady) _onReady(s);
          if (s is PlaybackFailed) _tryLiveFailover();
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
        child: Stack(
          fit: StackFit.expand,
          children: [
            HtmlElementView.fromTagName(
              tagName: 'video',
              onElementCreated: _onVideoElementCreated,
            ),
            // Over the <video>, which still plays the sound. Lets taps
            // through: the play/pause gesture is the layers' above.
            if (widget.args.isAudio)
              IgnorePointer(
                child: PlayerAudioArtwork(
                  poster: widget.args.poster,
                  title: _curTitle,
                  artist: widget.args.artist,
                ),
              ),
            // Cover nera fino al primo frame — mirrors TV's own version
            // (playback_screen/view.dart), the one thing web never had: the
            // bare <video> element shows whatever it's decoding the instant
            // a src/hls.js attaches, so without this the pre-resume frame
            // (or a decoder's own black flash) was directly visible. Kept up
            // until _videoStarted (see _onTimeUpdate's own gate), not just
            // "a source is attached" — see kResumeCoverSafetyTimeout's doc
            // for the backstop if the resume seek itself never lands.
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: _videoStarted ? 0.0 : 1.0,
                duration: motionDuration(const Duration(milliseconds: 400)),
                child: _loadingBackdrop(),
              ),
            ),
            BlocBuilder<PlaybackBloc, PlaybackState>(
              builder: (context, s) {
                if (_takeoverPrompt != null) {
                  return _TakeoverOverlay(
                      prompt: _takeoverPrompt!, onBack: _exit);
                }
                if (_fatalError != null) {
                  return _Overlay(
                    icon: Icons.error_outline_rounded,
                    text: _fatalError!,
                    onBack: _exit,
                    onRetry: _retryFatal,
                  );
                }
                if (s is PlaybackFailed) {
                  return _Overlay(
                    icon: Icons.error_outline_rounded,
                    text: s.errorMessage,
                    onBack: _exit,
                  );
                }
                if (s is! PlaybackReady) {
                  return _Overlay(
                    spinner: true,
                    background: _loadingBackdrop(),
                    text: switch (s) {
                      FetchingStreams() => 'Ricerca sorgenti…',
                      ResolvingMediaStream() => 'Risoluzione stream…',
                      PlaybackResolveProgress(:final message) => message,
                      _ => 'Avvio riproduzione…',
                    },
                    onBack: _exit,
                  );
                }
                final topBar = Align(
                  alignment: Alignment.topLeft,
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Indietro',
                            icon: const Icon(Icons.arrow_back,
                                color: Colors.white),
                            onPressed: _exit,
                          ),
                          // Flexible: on a phone the title plus up to six
                          // buttons overflowed the row and pushed the
                          // episode buttons off-screen.
                          Flexible(
                            child: Text(title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.white70, fontSize: 13)),
                          ),
                          if (_languageOptions.isNotEmpty)
                            PopupMenuButton<StreamSource>(
                              tooltip: 'Lingua',
                              icon: const Icon(Icons.translate_rounded,
                                  color: Colors.white70),
                              color: const Color(0xFF141428),
                              onSelected: _switchLanguage,
                              itemBuilder: (_) => [
                                for (final s in _languageOptions)
                                  CheckedPopupMenuItem<StreamSource>(
                                    value: s,
                                    checked: s.label == _curSourceLabel,
                                    child: Text(s.label,
                                        style: const TextStyle(
                                            color: Colors.white)),
                                  ),
                              ],
                            ),
                          IconButton(
                            tooltip: 'Sposta sulla TV',
                            icon: const Icon(Icons.cast_rounded,
                                color: Colors.white70),
                            onPressed: () {
                              final s = _cwSnapshot();
                              RemoteCast.instance.moveFromPlayer(
                                context,
                                RemoteCast.playFromArgs(
                                    widget.args.copyWith(
                                        title: _curTitle,
                                        sourceLabel: s.sourceLabel),
                                    s.cwId,
                                    _video.currentTime.toDouble()),
                                exit: _exit,
                              );
                            },
                          ),
                          IconButton(
                            tooltip: 'Informazioni',
                            icon: const Icon(Icons.info_outline_rounded,
                                color: Colors.white70),
                            onPressed: _openInfo,
                          ),
                          if (_audioTracks.length >= 2 || _subTracks.isNotEmpty)
                            PopupMenuButton<(bool, int)>(
                              tooltip: 'Tracce',
                              icon: const Icon(Icons.subtitles_outlined,
                                  color: Colors.white70),
                              color: const Color(0xFF141428),
                              onSelected: (v) {
                                final (audio, i) = v;
                                if (audio) {
                                  _selectAudio(_audioTracks[i]);
                                } else {
                                  _selectSubtitle(i);
                                }
                              },
                              itemBuilder: (_) => [
                                if (_audioTracks.length >= 2) ...[
                                  const PopupMenuItem<(bool, int)>(
                                    enabled: false,
                                    child: Text('Audio',
                                        style: TextStyle(
                                            color: Colors.white54,
                                            fontWeight: FontWeight.w700)),
                                  ),
                                  for (var i = 0; i < _audioTracks.length; i++)
                                    CheckedPopupMenuItem<(bool, int)>(
                                      value: (true, i),
                                      checked: i == _audioIdx,
                                      child: Text(_audioTracks[i].label,
                                          style: const TextStyle(
                                              color: Colors.white)),
                                    ),
                                ],
                                if (_audioTracks.length >= 2 &&
                                    _subTracks.isNotEmpty)
                                  const PopupMenuDivider(),
                                if (_subTracks.isNotEmpty) ...[
                                  const PopupMenuItem<(bool, int)>(
                                    enabled: false,
                                    child: Text('Sottotitoli',
                                        style: TextStyle(
                                            color: Colors.white54,
                                            fontWeight: FontWeight.w700)),
                                  ),
                                  CheckedPopupMenuItem<(bool, int)>(
                                    value: (false, -1),
                                    checked: _subIdx < 0,
                                    child: const Text('Nessuno',
                                        style: TextStyle(color: Colors.white)),
                                  ),
                                  for (var i = 0; i < _subTracks.length; i++)
                                    CheckedPopupMenuItem<(bool, int)>(
                                      value: (false, i),
                                      checked: i == _subIdx,
                                      child: Text(_subTracks[i].label,
                                          style: const TextStyle(
                                              color: Colors.white)),
                                    ),
                                ],
                              ],
                            ),
                          if (!widget.args.isLive)
                            PopupMenuButton<double>(
                              tooltip: 'Velocità',
                              icon: const Icon(Icons.speed_rounded,
                                  color: Colors.white70),
                              color: const Color(0xFF141428),
                              onSelected: _setSpeed,
                              itemBuilder: (_) => [
                                for (final v in kPlaybackSpeeds)
                                  CheckedPopupMenuItem<double>(
                                    value: v,
                                    checked: (_speed - v).abs() < 0.001,
                                    child: Text(playbackSpeedLabel(v),
                                        style: const TextStyle(
                                            color: Colors.white)),
                                  ),
                              ],
                            ),
                          if (!widget.args.isLive && _nav.hasPrevious) ...[
                            const SizedBox(width: 4),
                            IconButton(
                              icon: const Icon(Icons.skip_previous_rounded,
                                  color: Colors.white70),
                              tooltip: 'Episodio precedente',
                              onPressed: _resolvingEpisode
                                  ? null
                                  : _goToPreviousEpisode,
                            ),
                          ],
                          if (!widget.args.isLive && _nav.hasNext) ...[
                            IconButton(
                              icon: const Icon(Icons.skip_next_rounded,
                                  color: Colors.white70),
                              tooltip: 'Episodio successivo',
                              onPressed:
                                  _resolvingEpisode ? null : _goToNextEpisode,
                            ),
                          ],
                          if (_PhoneLandscape.isIOS)
                            IconButton(
                              tooltip: 'Schermo intero',
                              icon: const Icon(Icons.fullscreen_rounded,
                                  color: Colors.white70),
                              onPressed: _enterNativeFullscreen,
                            ),
                        ],
                      ),
                    ),
                  ),
                );
                if (!_PhoneLandscape.isIOS || _nativeFullscreenSeen) {
                  return topBar;
                }
                // iOS, until its player has been opened once: one big
                // button where the play button would be — the tap that
                // starts the video also takes it fullscreen, in landscape.
                return Stack(
                  children: [
                    topBar,
                    Center(
                      child: FilledButton.icon(
                        onPressed: _enterNativeFullscreen,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.black.withValues(alpha: .6),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 22, vertical: 14),
                          shape: const StadiumBorder(),
                        ),
                        icon: const Icon(Icons.fullscreen_rounded, size: 28),
                        label: const Text('Guarda a schermo intero',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ],
                );
              },
            ),
            if (_skipShown)
              Positioned(
                right: 28,
                bottom: 28,
                child: Builder(builder: (_) {
                  final outroToNext = _activeSkip!.type == SkipType.ed &&
                      _nav.hasNext &&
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
                        _goToNextEpisode();
                      } else {
                        _video.currentTime = _activeSkip!.end;
                        _dismissSkip();
                      }
                    },
                    onDismiss: _dismissSkip,
                  );
                }),
              ),
            if (_nextEpisodeSecs != null)
              Positioned(
                right: 28,
                bottom: 92,
                child: PointerNextEpisodeBanner(
                  secsRemaining: _nextEpisodeSecs!,
                  nextTitle: _nav.episodeIndex + 1 < _nav.episodeTitles.length
                      ? _nav.episodeTitles[_nav.episodeIndex + 1]
                      : null,
                  nextKind: _nav.episodeIndex + 1 < _nav.episodeList.length
                      ? episodeKindOf(widget.args.epPluginId,
                          _nav.episodeList[_nav.episodeIndex + 1])
                      : '',
                  onPlay: () {
                    setState(() => _nextEpisodeSecs = null);
                    _goToNextEpisode();
                  },
                  onDismiss: () => setState(() {
                    _nextEpisodeSecs = null;
                    _nextEpisodeDismissed = true;
                    _skipDismissed = true;
                  }),
                ),
              ),
            if (_info != null)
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
    );
    // The same tree shape whether rotated or not — swapping in a RotatedBox
    // only when needed would re-create the HtmlElementView, i.e. a new
    // <video> with nothing attached. The nested Navigator gives the
    // "Lingua"/"Tracce"/"Velocità" menus an overlay inside the rotation:
    // on the app's root one they'd open sideways.
    return ValueListenableBuilder<bool>(
      valueListenable: _phoneLandscape.rotateUi,
      builder: (context, rotateUi, child) {
        final mq = MediaQuery.of(context);
        final rotate = rotateUi && mq.size.height > mq.size.width;
        return RotatedBox(
          quarterTurns: rotate ? 1 : 0,
          child: MediaQuery(
            data: rotate ? mq.copyWith(size: mq.size.flipped) : mq,
            child: child!,
          ),
        );
      },
      child: Navigator(
        pages: [MaterialPage<void>(key: const ValueKey('player'), child: page)],
        onDidRemovePage: (_) {},
      ),
    );
  }
}

// ── Phone browsers: landscape while the player is open ─────────────────────
// A page may only lock the screen orientation while it is fullscreen
// (Chrome/Firefox on Android). The player is opened by a tap, so the
// fullscreen request normally still has the user activation it needs; if it
// was lost on the way (a slow source pick), the next tap on the player tries
// again. Leaving the player exits fullscreen, which drops the lock: the
// phone goes back to following the sensor.
//
// iPhone Safari (browser tab and home-screen PWA alike) has no fullscreen
// for a page and no orientation lock at all — only the <video>'s own native
// fullscreen, which needs a tap and the metadata loaded: on iOS the player
// offers that (WebPlaybackScreen._enterNativeFullscreen) and this class does
// nothing. Wherever else the lock failed, [rotateUi] turns the player itself
// 90° while the viewport is portrait: turning the phone sideways (rotation
// lock on or off) then shows it the right way up, as a native app would.
class _PhoneLandscape {
  bool _entered = false;
  bool _disposed = false;
  JSFunction? _retryOnTap;

  /// True while the player should be drawn rotated in a portrait viewport.
  final rotateUi = ValueNotifier<bool>(false);

  /// iPhone or iPad (iPadOS presents itself as a Mac with a touch screen).
  /// There the page can't lock the orientation and the <video>'s own player
  /// is the real fullscreen: the player offers that instead of turning
  /// itself sideways — a rotated <video> also broke the native controls'
  /// own fullscreen button.
  static final bool isIOS = () {
    try {
      final nav = web.window.navigator;
      final ua = nav.userAgent;
      return RegExp(r'iPhone|iPad|iPod').hasMatch(ua) ||
          (ua.contains('Macintosh') && nav.maxTouchPoints > 1);
    } catch (_) {
      return false;
    }
  }();

  static bool get _isPhone {
    try {
      final s = web.window.screen;
      return web.window.matchMedia('(pointer: coarse)').matches &&
          (s.width < s.height ? s.width : s.height) < 600;
    } catch (_) {
      return false;
    }
  }

  static bool get _canFullscreen {
    try {
      return (web.document.documentElement! as JSObject)
          .has('requestFullscreen');
    } catch (_) {
      return false;
    }
  }

  Future<void> enter() async {
    if (_disposed || isIOS || !_isPhone) return;
    if (!_canFullscreen) {
      rotateUi.value = true;
      return;
    }
    if (web.document.fullscreenElement != null) return;
    try {
      await web.document.documentElement!.requestFullscreen().toDart;
      _entered = true;
      await web.window.screen.orientation.lock('landscape').toDart;
      if (_disposed) return;
      rotateUi.value = false;
      _cancelRetry();
    } catch (_) {
      if (_disposed) return;
      rotateUi.value = true;
      if (!_entered) _armRetry();
    }
  }

  // Capture phase on window: sees the tap before Flutter (or the <video>'s
  // own controls) handle it, while it still carries user activation.
  void _armRetry() {
    if (_retryOnTap != null) return;
    _retryOnTap = ((web.Event _) {
      _cancelRetry();
      enter();
    }).toJS;
    web.window.addEventListener('pointerup', _retryOnTap, true.toJS);
  }

  void _cancelRetry() {
    final f = _retryOnTap;
    if (f == null) return;
    _retryOnTap = null;
    web.window.removeEventListener('pointerup', f, true.toJS);
  }

  void exit() {
    _disposed = true;
    _cancelRetry();
    rotateUi.dispose();
    if (!_entered) return;
    _entered = false;
    try {
      web.window.screen.orientation.unlock();
    } catch (_) {}
    try {
      if (web.document.fullscreenElement != null) web.document.exitFullscreen();
    } catch (_) {}
  }
}

class _Overlay extends StatelessWidget {
  final String text;
  final IconData? icon;
  final bool spinner;
  final VoidCallback onBack;
  final VoidCallback? onRetry;
  final Widget background;
  const _Overlay({
    required this.text,
    required this.onBack,
    this.icon,
    this.spinner = false,
    this.onRetry,
    this.background = const ColoredBox(color: Colors.black),
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        background,
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (spinner) const CircularProgressIndicator(color: Colors.white),
              if (icon != null)
                Icon(icon, color: const Color(0xFFFF5252), size: 48),
              const SizedBox(height: 16),
              Text(text,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70)),
              if (onRetry != null) ...[
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Riprova'),
                ),
              ],
            ],
          ),
        ),
        // Aligned, not a bare child of the expanding Stack: with the Stack's
        // tight full-screen constraints the IconButton grew to the whole
        // page (arrow on top of the spinner, a screen-sized hover oval).
        Align(
          alignment: Alignment.topLeft,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: IconButton(
                tooltip: 'Indietro',
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: onBack,
              ),
            ),
          ),
        ),
      ],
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
      child: Stack(
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(prompt.icon, color: Colors.white70, size: 48),
                  const SizedBox(height: 16),
                  Text(prompt.message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      OutlinedButton(
                        onPressed: onBack,
                        style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white),
                        child: Text(prompt.backLabel),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: prompt.onAction,
                        icon: const Icon(Icons.login_rounded),
                        label: Text(prompt.actionLabel),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
