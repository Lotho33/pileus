import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../../core/utils/mpv_volume.dart';
import '../../core/utils/perf_log.dart';

/// just_audio has no player of its own for Linux and Windows: this one is
/// libmpv, already in the app for the films. Only what AudioController uses:
/// addresses and files in a list, one after the other.
///
/// Not the just_audio_media_kit package: there a song that can't be opened
/// left the load waiting for ever, an episode was back at zero the moment it
/// ended, and a stream cut halfway counted as listened to the end.
class DesktopAudioEngine extends JustAudioPlatform {
  /// To call before the first song; nothing on the other systems.
  static void register() {
    if (kIsWeb || !(Platform.isLinux || Platform.isWindows)) return;
    JustAudioPlatform.instance = DesktopAudioEngine();
  }

  /// mpv's `ao`, for the tests: "null" plays in real time without a sound
  /// card.
  @visibleForTesting
  static String? output;

  final _players = <String, _MpvAudio>{};

  /// What mpv was told, in its own percent.
  @visibleForTesting
  double get mpvLevel => _players.values.last._mpv.state.volume;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    // Only now: libmpv is not loaded for who never plays a song.
    mk.MediaKit.ensureInitialized();
    final p = _players[request.id] = _MpvAudio(request.id);
    await p.ready();
    return p;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
      DisposePlayerRequest request) async {
    await _players.remove(request.id)?.close();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
      DisposeAllPlayersRequest request) async {
    final all = _players.values.toList();
    _players.clear();
    await Future.wait([for (final p in all) p.close()]);
    return DisposeAllPlayersResponse();
  }
}

class _MpvAudio extends AudioPlayerPlatform {
  _MpvAudio(super.id) {
    _subs = [
      _mpv.stream.playlist.listen(_onPlaylist),
      _mpv.stream.duration.listen((d) {
        if (d <= Duration.zero) return;
        _arrived();
        _duration = d;
        _opened();
        _emit();
      }),
      // Known for a stream without a length too.
      _mpv.stream.audioParams.listen((p) {
        if (p.sampleRate == null) return;
        _arrived();
        _opened();
      }),
      _mpv.stream.position.listen((p) {
        if (p > Duration.zero) _arrived();
        // Behind a seek or a change of song mpv still tells the old one.
        if (_seeks > 0 ||
            _coming != null ||
            _state == ProcessingStateMessage.loading ||
            _state == ProcessingStateMessage.completed ||
            _state == ProcessingStateMessage.idle) {
          return;
        }
        _position = p;
        _emit(moved: true);
      }),
      _mpv.stream.buffer.listen((b) {
        if (_coming != null) return;
        _buffered = b;
        _emit(moved: true);
      }),
      _mpv.stream.buffering.listen((on) {
        if (_state != ProcessingStateMessage.ready &&
            _state != ProcessingStateMessage.buffering) {
          return;
        }
        _state = on
            ? ProcessingStateMessage.buffering
            : ProcessingStateMessage.ready;
        _emit();
      }),
      _mpv.stream.completed.listen((done) {
        if (done) _onEnd();
      }),
      _mpv.stream.error.listen(_onError),
    ];
  }

  final _mpv = mk.Player(
      configuration: const mk.PlayerConfiguration(
          title: 'Pileus', logLevel: mk.MPVLogLevel.error));
  late final List<StreamSubscription<Object?>> _subs;
  final _events = StreamController<PlaybackEventMessage>.broadcast();

  ProcessingStateMessage _state = ProcessingStateMessage.idle;
  Duration _position = Duration.zero;
  Duration _buffered = Duration.zero;
  Duration? _duration;
  int _index = 0;
  // The entry playing, whatever its place in the list: taking away the one
  // before it is not a change of song.
  Object? _entry;
  int _entries = 0;
  // mpv went on to this one by itself and is opening it. Told only once it
  // plays: if it can't, the one before is simply over, and who keeps the
  // queue tries or skips the next.
  ({Object? entry, int index})? _coming;
  int _seeks = 0;
  bool _playing = false;
  double _speed = 1;
  LoopModeMessage _loop = LoopModeMessage.off;
  Completer<void>? _opening;
  String? _lastError;

  Future<void> ready() async {
    final native = _mpv.platform;
    if (native is! mk.NativePlayer) return;
    // A connection dropped halfway is taken up again from there.
    await native.setProperty('stream-lavf-o',
        'reconnect=1,reconnect_on_network_error=1,reconnect_delay_max=5');
    if (DesktopAudioEngine.output case final ao?) {
      await native.setProperty('ao', ao);
    }
  }

  bool _closed = false;

  /// A stop closes the player under whatever was still on its way to it.
  Future<void> _do(Future<void> Function(mk.Player mpv) what) async {
    if (_closed) return;
    try {
      await what(_mpv);
    } on AssertionError {
      if (!_closed) rethrow;
    }
  }

  Future<void> close() async {
    _closed = true;
    _abort();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    await _mpv.dispose();
    await _events.close();
  }

  // ── what it tells ─────────────────────────────────────────────────────────

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  DateTime _toldAt = DateTime(0);
  Duration _toldPosition = Duration.zero;

  /// [moved]: only time went by. mpv says so twenty times a second, and
  /// just_audio counts by itself from the last event: one a second will do,
  /// unless it is somewhere else than it should be.
  void _emit({bool moved = false, String? error}) {
    if (_events.isClosed) return;
    final now = DateTime.now();
    if (moved) {
      final since = now.difference(_toldAt);
      final expected =
          _toldPosition + (_playing ? since * _speed : Duration.zero);
      if (since < const Duration(seconds: 1) &&
          (_position - expected).abs() < const Duration(milliseconds: 300)) {
        return;
      }
    }
    _toldAt = now;
    _toldPosition = _position;
    _events.add(PlaybackEventMessage(
      processingState: _state,
      updateTime: now,
      updatePosition: _position,
      bufferedPosition: _buffered,
      duration: _duration,
      icyMetadata: null,
      currentIndex: _index,
      androidAudioSessionId: null,
      errorCode: error == null ? null : 1,
      errorMessage: error,
    ));
  }

  // ── what mpv tells ────────────────────────────────────────────────────────

  /// The stream stopped well before the song did.
  bool get _cutShort {
    final d = _duration;
    return d != null && _position < d - const Duration(seconds: 5);
  }

  void _failHere(String why) {
    perf('audio: mpv: $why');
    _state = ProcessingStateMessage.idle;
    unawaited(_do((m) => m.pause()));
    _emit(error: why);
  }

  void _onPlaylist(mk.Playlist l) {
    if (_state == ProcessingStateMessage.loading || l.medias.isEmpty) return;
    final now = l.medias[l.index].extras?['entry'];
    if (now != _entry) {
      // By itself, and too early: still the song before, to be opened again
      // from here.
      if (_state != ProcessingStateMessage.idle && _cutShort) {
        return _failHere('cut short at $_position of $_duration');
      }
      _coming = (entry: now, index: l.index);
      return;
    }
    _coming = null;
    if (l.index == _index) return;
    _index = l.index;
    _emit();
  }

  void _arrived() {
    final c = _coming;
    if (c == null) return;
    _coming = null;
    _entry = c.entry;
    _index = c.index;
    _position = _buffered = Duration.zero;
    _duration = null;
    _state = ProcessingStateMessage.ready;
    _emit();
  }

  void _over() {
    _state = ProcessingStateMessage.completed;
    _position = _duration ?? _position;
    _emit();
  }

  void _onEnd() {
    if (_state == ProcessingStateMessage.loading ||
        _state == ProcessingStateMessage.idle ||
        _coming != null ||
        _loop != LoopModeMessage.off ||
        _index < _mpv.state.playlist.medias.length - 1) {
      return;
    }
    if (_cutShort) {
      return _failHere('cut short at $_position of $_duration');
    }
    _over();
  }

  void _opened() {
    final o = _opening;
    if (o != null && !o.isCompleted) o.complete();
  }

  void _onError(String e) {
    _lastError = e;
    perf('audio: mpv: $e');
    // Most of what mpv calls an error doesn't stop it (a damaged frame, one
    // connection out of two): this does.
    if (!e.startsWith('Failed to ')) return;
    if (_coming != null) {
      _coming = null;
      unawaited(_do((m) => m.pause()));
      return _over();
    }
    if (_state != ProcessingStateMessage.loading) return _failHere(e);
    final o = _opening;
    if (o != null && !o.isCompleted) {
      o.completeError(PlatformException(code: '1', message: e));
    }
  }

  void _abort() {
    final o = _opening;
    if (o != null && !o.isCompleted) {
      o.completeError(
          PlatformException(code: 'abort', message: 'Loading interrupted'));
    }
  }

  // ── what it is asked ──────────────────────────────────────────────────────

  mk.Media _media(AudioSourceMessage s) {
    if (s is! UriAudioSourceMessage) {
      throw UnsupportedError('${s.runtimeType}');
    }
    return mk.Media(s.uri,
        httpHeaders: s.headers, extras: {'entry': ++_entries});
  }

  List<mk.Media> _medias(AudioSourceMessage s) => [
        if (s is ConcatenatingAudioSourceMessage)
          for (final c in s.children) ..._medias(c)
        else
          _media(s)
      ];

  @override
  Future<LoadResponse> load(LoadRequest r) async {
    _abort();
    final opening = _opening = Completer<void>();
    final medias = _medias(r.audioSourceMessage);
    _state = ProcessingStateMessage.loading;
    _index = r.initialIndex ?? 0;
    _position = r.initialPosition ?? Duration.zero;
    _buffered = Duration.zero;
    _duration = null;
    _coming = null;
    _lastError = null;
    _emit();
    if (medias.isEmpty) {
      await _do((m) => m.stop());
      _state = ProcessingStateMessage.idle;
      _emit();
      return LoadResponse(duration: null);
    }
    _entry = medias[_index].extras?['entry'];
    try {
      // Listened to before mpv starts: its answer may come first.
      final opened = opening.future.timeout(const Duration(seconds: 30),
          onTimeout: () => throw PlatformException(
              code: '1', message: _lastError ?? 'No answer'));
      await Future.wait([
        opened,
        _do((m) => m.open(mk.Playlist(medias, index: _index), play: false)),
      ], eagerError: true);
      if (_position > Duration.zero) await _do((m) => m.seek(_position));
    } catch (_) {
      // Unless another load has taken over.
      if (_opening == opening) {
        _state = ProcessingStateMessage.idle;
        _emit();
      }
      rethrow;
    }
    if (_opening != opening) {
      throw PlatformException(code: 'abort', message: 'Loading interrupted');
    }
    _state = ProcessingStateMessage.ready;
    if (_playing) await _do((m) => m.play());
    _emit();
    return LoadResponse(duration: _duration);
  }

  bool get _loaded =>
      _state != ProcessingStateMessage.loading &&
      _state != ProcessingStateMessage.idle;

  @override
  Future<PlayResponse> play(PlayRequest r) async {
    _playing = true;
    if (_loaded) await _do((m) => m.play());
    _emit();
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest r) async {
    _playing = false;
    if (_loaded) await _do((m) => m.pause());
    _emit();
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest r) async {
    if (!_loaded) return SeekResponse();
    final to = r.position ?? Duration.zero;
    final i = r.index;
    final jump = i != null && i != _index;
    if (jump) {
      _entry = _mpv.state.playlist.medias[i].extras?['entry'];
      _index = i;
      _buffered = Duration.zero;
      _duration = null;
    }
    _coming = null;
    _position = to;
    final ended = _state == ProcessingStateMessage.completed;
    if (ended) _state = ProcessingStateMessage.ready;
    // At once: until told otherwise just_audio thinks the song is over, and a
    // play right after this would end it again.
    _emit();
    _seeks++;
    try {
      if (jump) await _do((m) => m.jump(i));
      await _do((m) => m.seek(to));
    } finally {
      _seeks--;
    }
    // At the end of the list mpv paused itself.
    if (ended && _playing) await _do((m) => m.play());
    _emit();
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async {
    await _do((m) => m.setVolume(mpvVolume(r.volume * 100)));
    return SetVolumeResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async {
    await _do((m) => m.setRate(_speed = r.speed));
    _emit();
    return SetSpeedResponse();
  }

  // Not used: the speed already leaves the voice as it is.
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest r) async =>
      SetPitchResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest r) async {
    _loop = r.loopMode;
    final mode = switch (r.loopMode) {
      LoopModeMessage.off => mk.PlaylistMode.none,
      LoopModeMessage.one => mk.PlaylistMode.single,
      LoopModeMessage.all => mk.PlaylistMode.loop,
    };
    await _do((m) => m.setPlaylistMode(mode));
    return SetLoopModeResponse();
  }

  // AudioQueue shuffles by itself.
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
          SetShuffleModeRequest r) async =>
      SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
          SetShuffleOrderRequest r) async =>
      SetShuffleOrderResponse();

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
      ConcatenatingInsertAllRequest r) async {
    var at = r.index;
    for (final media in [for (final c in r.children) ..._medias(c)]) {
      final end = _mpv.state.playlist.medias.length;
      await _do((m) => m.add(media));
      if (at < end) await _do((m) => m.move(end, at));
      at++;
    }
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
      ConcatenatingRemoveRangeRequest r) async {
    for (var i = r.startIndex; i < r.endIndex; i++) {
      await _do((m) => m.remove(r.startIndex));
    }
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
      ConcatenatingMoveRequest r) async {
    // mpv counts the place before the entry is taken out.
    await _do((m) => m.move(r.currentIndex,
        r.currentIndex > r.newIndex ? r.newIndex : r.newIndex + 1));
    return ConcatenatingMoveResponse();
  }
}
