import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;

import '../../core/di/injection.dart';
import '../../core/grpc/clients/media_client.dart';
import '../../core/perf_profile.dart' show isAndroidTv;
import '../../core/utils/media_type.dart' show MediaKind;
import '../media/plugin_kinds.dart';

// The TV side of the remote control (telecomando, RemotePlayerState in
// media.proto): while the TV app is open and paired it long-polls mycelium
// for the commands a phone on the home network sends, and reports what it
// shows. The phone never talks to the TV directly.
//
// Commands land on:
//   - the arrows/OK/Back: pressed on the app's own window (Android only,
//     MainActivity "pressKey"), so they go through focus exactly like the
//     TV remote's;
//   - player commands: the open player ([RemotePlayerControl]);
//   - text: the screen with a text field open ([RemoteTextSink]).

/// What an open player exposes to the remote control.
class RemotePlayerControl {
  /// Its state now (title, position, tracks…).
  final RemotePlayerState Function() state;

  /// Carries out a player command (actions, seek, tracks).
  final void Function(RemoteCommand) handle;

  const RemotePlayerControl({required this.state, required this.handle});
}

/// A text field a phone can type into (the search).
class RemoteTextSink {
  final void Function(String text) setText;
  const RemoteTextSink(this.setText);
}

class RemoteReceiver {
  RemoteReceiver._();
  static final instance = RemoteReceiver._();

  static const _device = MethodChannel('pileus/device');
  static const _positionEvery = Duration(seconds: 5);

  bool _running = false;
  int _generation = 0;
  Int64 _afterSeq = Int64.ZERO;
  RemotePlayerControl? _player;

  // Music goes on behind the other pages; a film on top of it is what the
  // phone drives.
  RemotePlayerControl? _background;
  RemotePlayerControl? get _driven => _player ?? _background;

  /// A film is on screen.
  bool get playerOpen => _player != null;

  /// Search fields open, newest last: a phone types into the top one (the
  /// full search opened over the quick one, not the quick one under it).
  final List<RemoteTextSink> _texts = [];
  RemoteTextSink? get _text => _texts.isEmpty ? null : _texts.last;
  Timer? _debounce;
  Timer? _positionTick;

  /// The arrows/OK/Back can be pressed for the phone (Android TV).
  static bool get navigation => !kIsWeb && Platform.isAndroid;

  static String get platform {
    if (kIsWeb) return 'webtv';
    if (Platform.isAndroid) return isAndroidTv ? 'androidtv' : 'android';
    return 'desktop';
  }

  /// Starts polling (paired, app in the foreground). Idempotent.
  void start() {
    if (_running) return;
    _running = true;
    // Coming back from the background: the player is still mounted, so
    // attachPlayer() will not run again to arm the position tick.
    if (_player != null && _positionTick == null) {
      _positionTick = Timer.periodic(_positionEvery, (_) => _report());
    }
    _loop(++_generation);
  }

  /// Stops polling (unpaired, app in the background).
  void stop() {
    _running = false;
    _generation++;
    _positionTick?.cancel();
    _positionTick = null;
  }

  // ── Players and text fields ───────────────────────────────────────────

  void attachPlayer(RemotePlayerControl c) {
    _player = c;
    _tick();
    changed();
  }

  /// What plays without a page of its own (music, podcasts); null: nothing.
  void setBackgroundPlayer(RemotePlayerControl? c) {
    if (c == null && _background == null) return;
    if (!identical(c, _background)) {
      _background = c;
      _tick();
    }
    changed();
  }

  void _tick() {
    _positionTick?.cancel();
    _positionTick = _driven == null
        ? null
        : Timer.periodic(_positionEvery, (_) => _report());
  }

  void detachPlayer(RemotePlayerControl c) {
    if (!identical(_player, c)) return;
    _player = null;
    _tick();
    changed();
  }

  void attachText(RemoteTextSink s) {
    _texts
      ..removeWhere((t) => identical(t, s))
      ..add(s);
    changed();
  }

  void detachText(RemoteTextSink s) {
    final before = _texts.length;
    _texts.removeWhere((t) => identical(t, s));
    if (_texts.length != before) changed();
  }

  /// Something a phone shows changed (play/pause, episode, tracks…): sent
  /// within a quarter of a second, several changes as one.
  void changed() {
    if (!_running || _debounce != null) return;
    _debounce = Timer(const Duration(milliseconds: 250), () {
      _debounce = null;
      _report();
    });
  }

  RemotePlayerState _state() {
    final s = _driven?.state() ?? RemotePlayerState();
    // The search is behind the player while one is open: no typing then.
    s.textInput = _text != null && _player == null;
    return s;
  }

  Future<void> _report() async {
    if (!_running) return;
    try {
      await getIt<MediaGrpcClient>().reportRemoteState(_state());
    } catch (_) {
      // Best effort: the next poll carries the state anyway.
    }
  }

  // ── Polling ──────────────────────────────────────────────────────────

  Future<void> _loop(int generation) async {
    var backoff = 1;
    while (_running && generation == _generation) {
      try {
        final r = await getIt<MediaGrpcClient>().pollRemote(PollRemoteRequest(
          afterSeq: _afterSeq,
          state: _state(),
          platform: platform,
          navigation: navigation,
        ));
        if (generation != _generation) return;
        backoff = 1;
        // A restarted server counts from 1 again.
        if (r.seq < _afterSeq) _afterSeq = Int64.ZERO;
        for (final c in r.commands) {
          if (c.seq > _afterSeq) _afterSeq = c.seq;
          await _apply(c);
        }
      } catch (e) {
        if (generation != _generation) return;
        // A mycelium without the remote control (older than 2.0.9): ask
        // again much later, not every half minute.
        if (e is GrpcError && e.code == StatusCode.unimplemented) {
          await Future<void>.delayed(const Duration(minutes: 5));
          continue;
        }
        debugPrint('pileus/remote: poll failed: $e');
        await Future<void>.delayed(Duration(seconds: backoff));
        backoff = math.min(backoff * 2, 30);
      }
    }
  }

  // Android KeyEvent codes for the arrows/OK/Back.
  static const _keyCodes = {
    RemoteAction.REMOTE_KEY_UP: 19,
    RemoteAction.REMOTE_KEY_DOWN: 20,
    RemoteAction.REMOTE_KEY_LEFT: 21,
    RemoteAction.REMOTE_KEY_RIGHT: 22,
    RemoteAction.REMOTE_KEY_OK: 23,
    RemoteAction.REMOTE_KEY_BACK: 4,
  };

  /// Set by the app shell: back to the home screen (the system's own Home
  /// key can't be pressed from inside an app).
  void Function()? goHome;

  /// Set by the app shell: opens the player on a source a phone sent
  /// ("Guarda su TV", "Sposta sulla TV").
  void Function(RemotePlay play)? play;

  /// Set by the app shell: a phone on another profile asks to drive this TV
  /// (the dialog in remote_access_dialog.dart). Not awaited: the polls go
  /// on while it is on screen.
  void Function(RemoteCommand request)? accessRequest;

  Future<void> _apply(RemoteCommand c) async {
    if (c.hasAccessRequest()) {
      accessRequest?.call(c);
      return;
    }
    if (c.hasPlay()) {
      play?.call(c.play);
      return;
    }
    if (c.hasText()) {
      if (_player == null) _text?.setText(c.text);
      return;
    }
    if (c.hasAction()) {
      final code = _keyCodes[c.action];
      if (code != null) {
        if (navigation) {
          try {
            await _device.invokeMethod('pressKey', {'code': code});
          } catch (_) {}
        }
        return;
      }
      if (c.action == RemoteAction.REMOTE_KEY_HOME) {
        goHome?.call();
        return;
      }
    }
    _driven?.handle(c);
    changed();
  }
}

/// The `/player` route `extra` for a phone's [RemotePlay] — the fields of a
/// Continue Watching resume (continue_watching_launch.dart).
Map<String, dynamic> remotePlayExtra(RemotePlay p) => <String, dynamic>{
      'streamId': p.streamId,
      'takeOver': true,
      'seekTo': p.startAt.round(),
      // [RemotePlay] carries no media type, so a song sent here would open on
      // the black video surface and write a Continue Watching row. Same
      // fallback as a resume (continue_watching_launch.dart): what the plugin
      // is for, learnt when the plugin list is fetched.
      if (PluginKinds.isAudio(p.pluginId))
        'mediaType': PluginKinds.ofId(p.pluginId) == MediaKind.music
            ? 'music'
            : 'podcast',
      'poster': p.poster,
      if (p.backdrop.isNotEmpty) 'backdrop': p.backdrop,
      'parentId': p.parentId,
      if (p.title.isNotEmpty) 'title': p.title,
      'showTitle': p.showTitle,
      'plot': p.plot,
      if (p.sourceLabel.isNotEmpty) 'sourceLabel': p.sourceLabel,
      if (p.parentId.isNotEmpty) 'pluginId': p.pluginId,
      if (p.isLive) ...{
        'isLive': true,
        'livePluginId': p.pluginId,
        if (p.liveMediaId.isNotEmpty) 'liveMediaId': p.liveMediaId,
      },
    };
