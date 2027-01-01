import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/auth_interceptor.dart';
import '../../core/grpc/clients/media_client.dart' show CatalogItem;
import '../../core/grpc/grpc_errors.dart';
import '../../core/perf_profile.dart' show tvUi;
import '../../core/utils/perf_log.dart';
import '../auth/bloc/auth_bloc.dart';
import '../auth/bloc/auth_event.dart';
import '../auth/bloc/auth_state.dart';
import '../downloads/device/device_files.dart' show localFileLength;
import '../media/bloc/continue_watching_bloc.dart';
import '../media/bloc/continue_watching_event.dart';
import '../media/data/media_repository.dart';
import '../media/plugin_kinds.dart';
import '../player/cw_progress.dart' show bareDeviceLabel;
import '../player/source_preference.dart';
import 'audio_downloads.dart';
import 'audio_history.dart';
import 'audio_queue.dart';
import 'audio_session_handler.dart';
import 'audio_track.dart';

/// Music and podcast playback, app-wide: it goes on while browsing, with the
/// screen off and with the app in the background (AudioSessionHandler shows
/// it on the lock screen). The mini player and the "In riproduzione" page
/// only draw this.
///
/// A stream address has to be asked to the server and expires, so the queue
/// lives here ([AudioQueue]) and the player only ever holds the track playing
/// and, once that is under way, the next one — enough to go from one to the
/// other without a gap.
class AudioController extends ChangeNotifier {
  AudioController._();
  static final instance = AudioController._();

  final queue = AudioQueue();
  AudioPlayer? _player;
  AudioSessionHandler? _session;
  final _subs = <StreamSubscription<Object?>>[];

  // Bumped by every load/stop: an answer for an older one is dropped.
  int _gen = 0;
  bool _loading = false;
  bool _wantPlay = false;
  String? _error;
  bool _elsewhere = false;
  Duration _startAt = Duration.zero;
  // A seek asked for while the track loads: it wins over the resume point,
  // even at zero.
  bool _seeked = false;

  QueueEntry? _loaded; // what the player is on
  QueueEntry? _preloaded; // what it holds after that
  QueueEntry? _preloading;
  QueueEntry? _preloadFailed;
  // Address expired mid-listen: asked again once per load.
  bool _reopened = false;
  Duration _reopenedAt = Duration.zero;

  /// Finds the server again when the network changed (see recoverServer);
  /// false when it wasn't answering where it was.
  @visibleForTesting
  Future<bool> Function() recover = () => recoverServer('audio');
  @visibleForTesting
  Duration recoverPause = const Duration(seconds: 2);
  // How long the network is waited for: a tunnel, or the way from the home
  // Wi-Fi to the mobile network. Less for who has just tapped a song and is
  // looking at the page.
  static const _patience = Duration(minutes: 3);
  static const _patienceTapped = Duration(seconds: 20);
  int _skipped = 0;

  Timer? _heartbeat;
  bool _finishedEpisode = false;
  Timer? _sleepTimer;
  DateTime? _sleepAt;
  bool _sleepAtEnd = false;

  // What is being played from ("Playlist · Rock"), for the top of the page.
  String _context = '';
  String get context => _context;

  /// The album, playlist or artist of [context], to go back to it.
  CatalogItem? get source => _source;
  CatalogItem? _source;
  // Songs whose radio was already added, or can't be: asked once each.
  final _extended = <String>{};

  static const _kSpeed = 'podcast_speed';
  static const _kAutoplay = 'audio_autoplay';
  static const _kVolume = 'audio_volume';
  static const _kSilence = 'podcast_skip_silence';
  static SharedPreferences? get _prefs =>
      getIt.isRegistered<SharedPreferences>()
          ? getIt<SharedPreferences>()
          : null;

  AudioTrack? get track => queue.current?.track;

  /// Only what is playing, and from where: for the lists that mark it. The
  /// controller itself also tells of every pause and buffering, which used to
  /// redraw whole pages of covers.
  final nowPlaying = ValueNotifier<(AudioTrack?, String)>((null, ''));

  /// The second playback is at, for the progress bars: the player reports five
  /// times as often, each a frame of the whole screen for a bar that moved
  /// less than a pixel.
  final second = ValueNotifier<int>(0);

  @override
  void notifyListeners() {
    nowPlaying.value = (track, _context);
    second.value = position.inSeconds;
    super.notifyListeners();
  }

  bool get active => track != null;
  bool get loading => _loading;
  bool get playing => _loading ? _wantPlay : (_player?.playing ?? false);
  String? get error => _error;

  /// The profile is playing on another device: [retry] with takeOver moves
  /// playback here.
  bool get elsewhere => _elsewhere;

  /// Podcasts only; kept on this device.
  double get speed =>
      track?.isPodcast ?? false ? _prefs?.getDouble(_kSpeed) ?? 1 : 1;

  /// Podcasts, on Android only: the pauses between words are cut short.
  bool get skipSilence => _prefs?.getBool(_kSilence) ?? false;
  static bool get canSkipSilence =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  void setSkipSilence(bool on) {
    _prefs?.setBool(_kSilence, on);
    _applySilence();
    _changed();
  }

  void _applySilence() {
    if (!canSkipSilence) return;
    unawaited(_player
        ?.setSkipSilenceEnabled(skipSilence && (track?.isPodcast ?? false))
        .catchError((Object _) {}));
  }

  /// 0 to 1, kept on this device: for the computers, where the app has its own
  /// (phones and TVs have keys for it).
  double get volume => _volume ?? _prefs?.getDouble(_kVolume) ?? 1;
  double? _volume;

  /// [save]: false while the slider is being dragged.
  Future<void> setVolume(double v, {bool save = true}) async {
    v = _volume = v.clamp(0.0, 1.0);
    if (save) await _prefs?.setDouble(_kVolume, v);
    await _player?.setVolume(v);
    notifyListeners();
  }

  /// Similar songs go on when the queue ends.
  bool get autoplay => _prefs?.getBool(_kAutoplay) ?? true;
  void setAutoplay(bool on) {
    _prefs?.setBool(_kAutoplay, on);
    if (on) unawaited(_extend());
    _changed();
  }

  DateTime? get sleepAt => _sleepAt;
  bool get sleepAtEnd => _sleepAtEnd;

  Duration get position =>
      _loading || _loaded == null ? _startAt : _player?.position ?? _startAt;
  Duration get duration {
    // Nothing on the player yet: it still holds the finished track.
    final d = _loading || _loaded == null ? null : _player?.duration;
    return d != null && d > Duration.zero
        ? d
        : track?.duration ?? Duration.zero;
  }

  Duration get buffered =>
      _loading ? Duration.zero : _player?.bufferedPosition ?? Duration.zero;

  bool get canSkipNext => queue.next != null;

  Future<AudioPlayer> _ensurePlayer() async {
    final existing = _player;
    if (existing != null) return existing;
    final p = _player = AudioPlayer(
      useProxyForRequestHeaders: false,
      // Minutes ahead, not the usual 50 s: the whole song is in before the
      // tunnel, and usually the start of the next. About 1 MB a minute; the
      // player's own size limit (13 MB) still applies.
      audioLoadConfiguration: const AudioLoadConfiguration(
        androidLoadControl: AndroidLoadControl(
          minBufferDuration: Duration(minutes: 2),
          maxBufferDuration: Duration(minutes: 5),
        ),
      ),
    );
    if (volume != 1) unawaited(p.setVolume(volume));
    // The first two act on the player, which refuses that inside one of its
    // own events: they run right after it.
    _subs
      ..add(p.sequenceStateStream.listen((s) => Future(() => _onSequence(s))))
      ..add(p.playerStateStream.listen((s) => Future(() => _onPlayerState(s))))
      ..add(p.playbackEventStream
          .listen((_) => _session?.sync(), onError: (Object _) {}))
      ..add(p.errorStream.listen(_onPlayerError))
      ..add(p.positionStream.listen(_onPosition))
      // Another profile, or none: its music doesn't go on for the next one.
      ..add(getIt<AuthBloc>().stream.listen((s) {
        final left = s is ServerDiscoveryRequired ||
            s is DevicePairingRequired ||
            s is ProfileSelectionRequired;
        if (left || s is AuthenticatedState && s.activeProfileId != _profile) {
          stop();
        }
      }));
    // A TV app has no background playback, so no media session either: the
    // keys come through TvAudioHost.
    if (!tvUi) _session = await AudioSessionHandler.start(this);
    return p;
  }

  String? _profile;

  // ── what the UI calls ─────────────────────────────────────────────────────

  /// Plays [tracks] from [index]. A single song goes on with its radio
  /// ([AudioTrack.radioId]) or, without one, with the songs played last.
  Future<void> play(List<AudioTrack> tracks,
      {int index = 0,
      bool shuffle = false,
      Duration? from,
      String context = '',
      CatalogItem? source}) async {
    if (tracks.isEmpty) return;
    _saveProgress();
    // "At the end of this track" was about the track being left. A timer set
    // for a time stays: who falls asleep to music may still change the album.
    _sleepAtEnd = false;
    _context = context;
    _source = source;
    _extended.clear();
    queue.set(tracks, index: index, shuffle: shuffle);
    if (tracks.length == 1 && source == null) _addRecent(tracks.single);
    PluginKinds.note(tracks[index].pluginId, tracks[index].mediaType);
    unawaited(_extend());
    await _load(from: from);
  }

  /// After [t], started alone and with no radio: the other songs played last,
  /// from the same plugin. An album of one song ends where it ends, and
  /// "repeat all" on a song alone repeats that song.
  void _addRecent(AudioTrack t) {
    if (t.isPodcast ||
        t.radioId.isNotEmpty ||
        queue.repeat == AudioRepeat.all) {
      return;
    }
    final had = {for (final e in queue.entries) e.track.id};
    queue.addAll(
        AudioHistory.recent(t.pluginId).where((x) => !had.contains(x.id)));
  }

  /// With the last song of the queue playing, adds the songs its radio
  /// gives: music goes on until it's stopped. A song started alone gets them
  /// even with [autoplay] off: it is how a search result is listened to.
  Future<void> _extend() async {
    final entry = queue.current;
    final t = entry?.track;
    if (entry == null ||
        t == null ||
        t.isPodcast ||
        t.radioId.isEmpty ||
        queue.upcoming.isNotEmpty ||
        queue.repeat != AudioRepeat.off ||
        !autoplay && queue.entries.length > 1 ||
        !_extended.add(t.id)) {
      return;
    }
    try {
      final r = await getIt<MediaRepository>()
          .browse(t.pluginId, t.radioId, '', cache: true);
      // Another song or list was started meanwhile.
      if (queue.current != entry || queue.upcoming.isNotEmpty) return;
      final had = {for (final e in queue.entries) e.track.id};
      queue.addAll(
          tracksOf(t.pluginId, r.items).where((x) => !had.contains(x.id)));
      notifyListeners();
    } catch (e) {
      // Tried again if it's played again.
      _extended.remove(t.id);
      perf('audio: radio failed: $e');
    }
  }

  /// The radio of the song playing: it plays on, songs like it take the place
  /// of what was queued. false: the radio didn't come, nothing changed.
  Future<bool> radioFromCurrent(String context) async {
    final entry = queue.current;
    if (entry == null) return false;
    final t = entry.track;
    try {
      final r = await getIt<MediaRepository>()
          .browse(t.pluginId, t.radioId, '', cache: true);
      final songs =
          tracksOf(t.pluginId, r.items).where((x) => x.id != t.id).toList();
      if (songs.isEmpty || queue.current != entry) return false;
      queue.repeat = AudioRepeat.off;
      _context = context;
      _source = null;
      _extended.clear();
      queue.goOnWith(songs);
      _queueChanged();
      return true;
    } catch (e) {
      perf('audio: radio failed: $e');
      return false;
    }
  }

  void toggle() => playing ? pause() : resume();

  void resume() {
    if (!active) return;
    _wantPlay = true;
    if (_loading) {
      _changed();
    } else if (_error != null || _loaded == null) {
      retry();
    } else {
      if (_player!.processingState == ProcessingState.completed) {
        _player!.seek(Duration.zero);
      }
      unawaited(_player!.play());
    }
  }

  void pause() {
    _wantPlay = false;
    unawaited(_player?.pause());
    _saveProgress();
    if (_loading) _changed();
  }

  void next() {
    final n = queue.next;
    if (n != null) _go(n);
  }

  /// Back to the start first, to the previous track only within the first
  /// seconds — what every player does.
  void previous() {
    final p = queue.previous;
    if (p == null || position > const Duration(seconds: 4)) {
      seek(Duration.zero);
    } else {
      _go(p);
    }
  }

  /// Swiping back over a cover: always the track before.
  void previousTrack() {
    final p = queue.previous;
    p == null ? seek(Duration.zero) : _go(p);
  }

  void jumpTo(QueueEntry e) => _go(e);

  void _go(QueueEntry e) {
    _saveProgress();
    if (queue.moveTo(e)) _load();
  }

  void seek(Duration to) {
    final d = duration;
    if (to < Duration.zero) to = Duration.zero;
    if (d > Duration.zero && to > d) to = d;
    if (_loading || _loaded == null) {
      _startAt = to;
      _seeked = true;
      notifyListeners();
    } else {
      unawaited(_player!.seek(to));
    }
  }

  void seekBy(Duration by) => seek(position + by);

  Future<void> setSpeed(double v) async {
    await _prefs?.setDouble(_kSpeed, v);
    await _player?.setSpeed(speed);
    _changed();
  }

  void toggleShuffle() {
    queue.setShuffle(!queue.shuffled);
    _queueChanged();
  }

  void cycleRepeat() {
    queue.repeat = AudioRepeat
        .values[(queue.repeat.index + 1) % AudioRepeat.values.length];
    _queueChanged();
  }

  void _applyRepeat() =>
      unawaited(_player?.setLoopMode(!(track?.isPodcast ?? false) &&
              (queue.repeat == AudioRepeat.one ||
                  queue.repeat == AudioRepeat.all && queue.entries.length == 1)
          ? LoopMode.one
          : LoopMode.off));

  void playNext(AudioTrack t) {
    if (!active) {
      play([t]);
      return;
    }
    queue.playNext(t);
    _queueChanged();
  }

  /// After the song playing, before the rest of its album or playlist.
  /// Returns what was queued, to take it back: not those waiting there
  /// already. null: nothing was playing, so it plays now.
  List<QueueEntry>? addToQueue(List<AudioTrack> tracks) {
    if (tracks.isEmpty) return const [];
    if (!active) {
      play(tracks);
      return null;
    }
    final added = [for (final t in tracks) queue.enqueue(t)].nonNulls.toList();
    _queueChanged();
    return added;
  }

  void clearQueued() {
    queue.clearQueued();
    _queueChanged();
  }

  void removeFromQueue(QueueEntry e) => removeAllFromQueue([e]);

  void removeAllFromQueue(Iterable<QueueEntry> entries) {
    entries.forEach(queue.remove);
    _queueChanged();
  }

  void moveUpcoming(int from, int to) {
    queue.moveUpcoming(from, to);
    _queueChanged();
  }

  /// [after] null: at the end of this track.
  void sleep(Duration? after) {
    cancelSleep();
    if (after == null) {
      _sleepAtEnd = true;
      _dropPreloaded();
    } else {
      _sleepAt = DateTime.now().add(after);
      _sleepTimer = Timer(after, () {
        cancelSleep();
        pause();
      });
    }
    notifyListeners();
  }

  void cancelSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepAtEnd = false;
    notifyListeners();
  }

  Future<void> retry({bool takeOver = false}) =>
      _load(from: position, takeOver: takeOver);

  /// Closes the player: the queue is gone and the notification with it.
  Future<void> stop() async {
    if (!active) return;
    _saveProgress();
    _gen++;
    queue.clear();
    _loading = _wantPlay = _elsewhere = _sleepAtEnd = false;
    _error = null;
    _loaded = _preloaded = _preloading = null;
    _sleepTimer?.cancel();
    _sleepAt = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _changed();
    await _player?.stop();
    getIt<MediaRepository>().releasePlayback();
  }

  /// A video is starting: one sound at a time.
  void pauseForVideo() {
    if (active && playing) pause();
  }

  // ── loading ───────────────────────────────────────────────────────────────

  Future<void> _load(
      {Duration? from,
      bool takeOver = false,
      bool auto = false,
      bool play = true,
      bool resumed = false,
      DateTime? giveUp}) async {
    final entry = queue.current;
    if (entry == null) return;
    final t = entry.track;
    final gen = ++_gen;
    _profile = _currentProfile;
    _loading = true;
    _wantPlay = play;
    _error = null;
    _elsewhere = false;
    _loaded = _preloaded = _preloading = _preloadFailed = null;
    _finishedEpisode = false;
    _startAt = from ?? Duration.zero;
    _seeked = false;
    if (!auto) _skipped = 0;
    _changed();
    try {
      final player = await _ensurePlayer();
      if (gen != _gen) return;
      // Off with the old track at once: what's on screen is the new one.
      await player.pause();
      if (from == null && t.isPodcast) {
        final resume = await _resumePoint(t);
        if (gen != _gen) return;
        // A seek made on the page meanwhile wins, also back to zero.
        if (!_seeked && _startAt == Duration.zero) _startAt = resume;
        notifyListeners();
      }
      final source = await _resolve(entry, takeOver: takeOver);
      if (gen != _gen) return;
      await player.setAudioSources([source], initialPosition: _startAt);
      if (gen != _gen) return;
      _started(entry);
      _loading = false;
      if (_wantPlay) unawaited(player.play());
      _changed();
    } on PlayerInterruptedException {
      // Replaced by a newer load.
    } catch (e) {
      if (gen != _gen) return;
      final until = giveUp ??
          DateTime.now().add(auto || resumed ? _patience : _patienceTapped);
      if (await _networkGone(e) && DateTime.now().isBefore(until)) {
        // Still this song, from here: skipping on would only go through the
        // list without a sound.
        await Future<void>.delayed(recoverPause);
        if (gen != _gen) return;
        perf('audio: no network, trying again');
        return _load(
            from: _startAt,
            takeOver: takeOver,
            auto: auto,
            play: _wantPlay,
            resumed: resumed,
            giveUp: until);
      }
      if (gen != _gen) return;
      _fail(e, auto: auto);
    }
  }

  /// Whether [e] is about the connection and not the song; looks for the
  /// server meanwhile.
  Future<bool> _networkGone(Object e) async {
    final call = e is TimeoutException ||
        e is GrpcError &&
            (e.code == StatusCode.unavailable ||
                e.code == StatusCode.deadlineExceeded);
    if (!call && e is! PlayerException) return false;
    try {
      final up = await recover();
      return call || !up;
    } catch (_) {
      return call;
    }
  }

  void _started(QueueEntry entry) {
    final t = entry.track;
    _loaded = entry;
    _reopened = false;
    _finishedEpisode = false;
    _skipped = 0;
    unawaited(_player?.setSpeed(speed));
    _applySilence();
    _applyRepeat();
    if (!t.isPodcast) AudioHistory.addRecent(t);
    unawaited(_extend());
    unawaited(_findAlbum(entry));
    _heartbeat?.cancel();
    _heartbeat = t.isPodcast
        ? Timer.periodic(const Duration(seconds: 15), (_) {
            if (playing) _saveProgress();
          })
        : null;
  }

  /// How long a song plays before its album is looked for: whoever skips
  /// through a list doesn't need it.
  @visibleForTesting
  Duration albumAfter = const Duration(seconds: 1);

  /// A song from a search, or liked long ago, doesn't say its album; its
  /// radio, which starts from the song itself, does.
  Future<void> _findAlbum(QueueEntry entry) async {
    final t = entry.track;
    if (t.isPodcast || t.album.isNotEmpty || t.radioId.isEmpty) return;
    await Future<void>.delayed(albumAfter);
    if (queue.current != entry) return;
    try {
      final r = await getIt<MediaRepository>()
          .browse(t.pluginId, t.radioId, '', cache: true);
      final same = tracksOf(t.pluginId, r.items)
          .where((x) => x.id == t.id && x.album.isNotEmpty)
          .firstOrNull;
      if (same == null || queue.current != entry) return;
      entry.track = t.withAlbumOf(same);
      AudioHistory.addRecent(entry.track);
      _changed();
    } catch (_) {
      // Only a name: the song plays on without it.
    }
  }

  void _fail(Object e, {bool auto = false}) {
    perf('audio: load failed: $e');
    if (isUnauthenticated(e)) {
      getIt<AuthBloc>().add(const SessionExpiredEvent());
    } else if (isProfileLocked(e)) {
      getIt<AuthBloc>().add(ProfileLockedEvent(_profile ?? ''));
    }
    // One unavailable song doesn't stop the list; three in a row is not
    // about the song.
    if (auto && !isPlayingElsewhere(e) && queue.next != null && _skipped < 3) {
      _skipped++;
      queue.moveTo(queue.next!);
      // Passing to the next one isn't a request to play: whoever paused
      // stays paused.
      _load(auto: true, play: _wantPlay);
      return;
    }
    _loading = _wantPlay = false;
    _elsewhere = isPlayingElsewhere(e);
    _error = e is PlayerException || e is String
        ? 'Riproduzione non riuscita'
        : grpcMessage(e);
    _changed();
  }

  Future<AudioSource> _resolve(QueueEntry entry,
      {bool takeOver = false}) async {
    final t = entry.track;
    // A track downloaded for offline play is played from the file, with no
    // server call at all (also for [_preload]): it starts with the phone in
    // airplane mode.
    final local = await _localSource(entry);
    if (local != null) return local;
    final repo = getIt<MediaRepository>();
    final streams = await repo.getStreams(t.pluginId, t.id);
    final id = choosePlaySource(streams.sources, pluginId: t.pluginId)?.id;
    if (id == null) throw 'no source';
    await for (final e in repo
        .resolveStream(t.pluginId, id, takeOver: takeOver)
        .timeout(const Duration(seconds: 30))) {
      if (!e.hasResult()) continue;
      final r = e.result;
      if (r.resolvedUrl.isEmpty) break;
      return AudioSource.uri(Uri.parse(r.resolvedUrl),
          headers: r.httpHeaders.isEmpty ? null : Map.of(r.httpHeaders),
          tag: entry);
    }
    throw 'no address';
  }

  /// This device's copy of the track, ready to play, or null. A file that is
  /// gone or emptied (a copy that never finished) is not "downloaded": the
  /// network path is the one that still works.
  Future<AudioSource?> _localSource(QueueEntry entry) async {
    final path = AudioDownloads.instance.fileFor(entry.track);
    if (path == null) return null;
    try {
      if (await localFileLength(path) <= 0) return null;
    } catch (_) {
      return null;
    }
    return AudioSource.file(path, tag: entry);
  }

  // The next track, resolved and handed to the player early. Not in the
  // first seconds: whoever is skipping through a list doesn't need it.
  Future<void> _preload() async {
    final player = _player;
    final n = queue.next;
    if (player == null ||
        n == null ||
        n == _preloaded ||
        n == _preloading ||
        n == _preloadFailed ||
        _sleepAtEnd ||
        queue.repeat == AudioRepeat.one ||
        position < const Duration(seconds: 8)) {
      return;
    }
    _preloading = n;
    final gen = _gen;
    try {
      // A podcast episode starts where it was left, which a source appended
      // here can't do: it is loaded when its turn comes.
      if (n.track.isPodcast) return;
      final source = await _resolve(n);
      if (gen != _gen || queue.next != n || _sleepAtEnd) return;
      await player.addAudioSource(source);
      if (gen == _gen) _preloaded = n;
      if (_session != null) unawaited(AudioSessionHandler.prepareArt(n.track));
    } catch (e) {
      perf('audio: preload failed: $e');
      _preloadFailed = n;
    } finally {
      if (_preloading == n && !n.track.isPodcast) _preloading = null;
    }
  }

  void _dropPreloaded() {
    _preloading = null;
    final p = _player;
    if (_preloaded == null || p == null) return;
    _preloaded = null;
    if (p.audioSources.length > 1) {
      unawaited(p.removeAudioSourceRange(1, p.audioSources.length));
    }
  }

  void _queueChanged() {
    unawaited(_extend());
    if (_preloaded != queue.next) _dropPreloaded();
    _applyRepeat();
    _changed();
  }

  // ── player events ─────────────────────────────────────────────────────────

  void _onSequence(SequenceState s) {
    final e = s.currentSource?.tag;
    if (_loading || e is! QueueEntry || e == _loaded || e != _preloaded) return;
    // The player went on to the preloaded track by itself: its position is
    // already the new one's.
    _saveProgress(ended: true);
    queue.moveTo(e);
    _preloaded = null;
    _started(e);
    _changed();
    unawaited(_player!.removeAudioSourceAt(0));
  }

  void _onPlayerState(PlayerState s) {
    if (!_loading &&
        _loaded != null &&
        s.processingState == ProcessingState.completed &&
        _player!.processingState == ProcessingState.completed &&
        _player!.playing) {
      _onCompleted();
      return;
    }
    _changed();
  }

  void _onCompleted() {
    _saveProgress();
    final n = queue.next;
    if (_sleepAtEnd || n == null) {
      final slept = _sleepAtEnd;
      _sleepAtEnd = false;
      _wantPlay = false;
      unawaited(_player!.pause());
      if (slept && n != null) {
        // Tomorrow starts from the next one.
        _gen++;
        queue.moveTo(n);
        _loaded = null;
        _startAt = Duration.zero;
      }
      _changed();
      return;
    }
    queue.moveTo(n);
    _load(auto: true);
  }

  void _onPosition(Duration _) {
    second.value = position.inSeconds;
    if (!_loading && _loaded != null && playing) unawaited(_preload());
  }

  void _onPlayerError(PlayerException e) {
    if (_loading || _loaded == null) return; // _load reports its own
    perf('audio: player error ${e.code} ${e.message}');
    final at = position;
    // Once per spot: on the road the connection drops more than once a song.
    if (!_reopened || (at - _reopenedAt).abs() > const Duration(seconds: 10)) {
      unawaited(_reopen(at));
    } else {
      _fail(e, auto: true);
    }
  }

  Future<void> _reopen(Duration at) async {
    final gen = ++_gen;
    final play = _wantPlay = _player?.playing ?? false;
    _loading = true;
    _startAt = at;
    _changed();
    // The address may be the home one, and the phone not home any more.
    try {
      await recover();
    } catch (_) {}
    if (gen != _gen) return;
    await _load(from: _startAt, play: play && _wantPlay, resumed: true);
    _reopened = true;
    _reopenedAt = at;
  }

  void _changed() {
    notifyListeners();
    _session?.sync();
  }

  // ── podcast progress ──────────────────────────────────────────────────────

  static String? get _currentProfile {
    try {
      return getIt<AuthInterceptor>().profileId;
    } catch (_) {
      return null;
    }
  }

  /// Where the episode was left: wherever it was listened to last, on any
  /// device if it's the show's last one (what the server keeps), else on
  /// this one.
  Future<Duration> _resumePoint(AudioTrack t) async {
    var at = AudioHistory.positions(t.pluginId)[t.id];
    if (t.showId.isNotEmpty) {
      try {
        final rows = await getIt<MediaRepository>()
            .getContinueWatching(pluginId: t.pluginId, parentId: t.showId)
            .timeout(const Duration(seconds: 3));
        for (final r in rows) {
          if (r.playableID != t.id || r.progressTime <= 0) continue;
          at = _newer(
              at,
              EpisodeProgress(Duration(seconds: r.progressTime.round()),
                  Duration(seconds: r.totalTime.round()), r.lastUpdated));
        }
      } catch (_) {}
    }
    return at == null || at.done ? Duration.zero : at.position;
  }

  /// Whose point to keep: the one written last, so an episode started again
  /// from the beginning on another device doesn't leave this one on the old
  /// point. An episode listened to in full stays finished. With no hour on
  /// one side there's nothing to order the two by, so the one further on
  /// wins: a save that never reached the server mustn't rewind anyone.
  static EpisodeProgress _newer(EpisodeProgress? mine, EpisodeProgress other) {
    if (mine == null) return other;
    // Finished on one device and half-listened on the other: nothing to
    // resume, it was heard to the end.
    if (mine.done || other.done) return mine.done ? mine : other;
    final a = mine.savedAt, b = other.savedAt;
    if (a != null && b != null) return b.isAfter(a) ? other : mine;
    return other.position > mine.position ? other : mine;
  }

  /// "Segna come ascoltato" and back.
  void markListened(AudioTrack t, bool listened) {
    if (listened) {
      final d =
          t.duration > Duration.zero ? t.duration : const Duration(minutes: 1);
      AudioHistory.savePosition(t, d, d);
    } else {
      AudioHistory.forgetPosition(t);
    }
    AudioHistory.changes.value++;
    unawaited(getIt<MediaRepository>()
        .deleteProgress(providerID: t.pluginId, playableID: t.id)
        .then((_) => _reloadContinue())
        .catchError((Object _) {}));
  }

  void _saveProgress({bool ended = false}) {
    final t = _loaded?.track;
    if (t == null || !t.isPodcast || _loading) return;
    final total = ended ? t.duration : duration;
    final at = ended ? total : position;
    if (at.inSeconds < 5) return;
    AudioHistory.savePosition(t, at, total);
    final repo = getIt<MediaRepository>();
    if (EpisodeProgress(at, total).done) {
      if (_finishedEpisode) return;
      _finishedEpisode = true;
      unawaited(repo
          .deleteProgress(providerID: t.pluginId, playableID: t.id)
          .then((_) => _reloadContinue())
          .catchError((Object _) {}));
      return;
    }
    _finishedEpisode = false;
    unawaited(repo
        .updateProgress(
            pluginId: t.pluginId,
            mediaId: t.id,
            parentId: t.showId,
            position: at,
            totalDuration: total,
            title: t.title,
            showTitle: t.subtitle,
            poster: t.cover)
        .then((r) {
      if (r != null && r.playbackElsewhere && playing && _loaded?.track == t) {
        _wantPlay = false;
        _player?.pause();
        final on = bareDeviceLabel(r.playingOn);
        _error = on.isEmpty
            ? 'In riproduzione su un altro dispositivo'
            : 'In riproduzione su «$on»';
        _elsewhere = true;
        _changed();
      } else if (!playing) {
        _reloadContinue();
      }
    }).catchError((Object _) {}));
  }

  void _reloadContinue() {
    try {
      getIt<ContinueWatchingBloc>().add(const LoadContinueWatchingEvent());
    } catch (_) {}
  }

  /// The system's own idea of what plays: focus, headphones unplugged.
  Future<void> configureSession({required bool podcast}) async {
    final s = await AudioSession.instance;
    await s.configure(podcast
        ? const AudioSessionConfiguration.speech()
        : const AudioSessionConfiguration.music());
  }

  /// For the session handler: what the player itself is doing.
  ProcessingState get processingState => _loading
      ? ProcessingState.loading
      : _player?.processingState ?? ProcessingState.idle;
  Stream<Duration> get positionStream =>
      _player?.positionStream ?? const Stream.empty();
}
