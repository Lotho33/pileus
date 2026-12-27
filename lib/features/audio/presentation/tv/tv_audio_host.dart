import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../../core/app_lifecycle.dart';
import '../../../../core/grpc/clients/media_client.dart';
import '../../../remote/remote_receiver.dart';
import '../../audio_controller.dart';

/// What a phone gets from the system's media session, for the TV app, which
/// has none (no background playback there): the remote's media keys, the
/// phone used as a remote, the screen kept on, silence once the app is left.
class TvAudioHost {
  TvAudioHost._();
  static final instance = TvAudioHost._();

  final _c = AudioController.instance;
  final _remote = RemoteReceiver.instance;
  late final _control = RemotePlayerControl(state: _state, handle: _handle);
  bool _awake = false;
  bool _attached = false;

  void attach() {
    if (_attached) return;
    _attached = true;
    _c.addListener(_onAudio);
    AppLifecycleReactor.instance.state.addListener(_onLifecycle);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    _c.removeListener(_onAudio);
    AppLifecycleReactor.instance.state.removeListener(_onLifecycle);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _remote.setBackgroundPlayer(null);
  }

  void _onAudio() {
    _remote.setBackgroundPlayer(_c.active ? _control : null);
    if (_c.playing == _awake) return;
    _awake = _c.playing;
    // The film player looks after the screen itself.
    if (_awake) {
      WakelockPlus.enable();
    } else if (!_remote.playerOpen) {
      WakelockPlus.disable();
    }
  }

  void _onLifecycle() {
    if (AppLifecycleReactor.instance.isBackgrounded && _c.playing) _c.pause();
  }

  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || !_c.active || _remote.playerOpen) return false;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.mediaPlayPause) {
      _c.toggle();
    } else if (k == LogicalKeyboardKey.mediaPlay) {
      _c.resume();
    } else if (k == LogicalKeyboardKey.mediaPause) {
      _c.pause();
    } else if (k == LogicalKeyboardKey.mediaStop) {
      _c.stop();
    } else if (k == LogicalKeyboardKey.mediaTrackNext) {
      _c.next();
    } else if (k == LogicalKeyboardKey.mediaTrackPrevious) {
      _c.previous();
    } else if (k == LogicalKeyboardKey.mediaFastForward) {
      _c.seekBy(const Duration(seconds: 30));
    } else if (k == LogicalKeyboardKey.mediaRewind) {
      _c.seekBy(const Duration(seconds: -15));
    } else {
      return false;
    }
    return true;
  }

  RemotePlayerState _state() {
    final t = _c.track;
    if (t == null) return RemotePlayerState();
    return RemotePlayerState(
      phase: _c.loading
          ? RemotePlayerState_Phase.LOADING
          : _c.playing
              ? RemotePlayerState_Phase.PLAYING
              : RemotePlayerState_Phase.PAUSED,
      pluginId: t.pluginId,
      mediaId: t.id,
      parentId: t.showId,
      title: t.title,
      showTitle: t.subtitle,
      poster: t.cover,
      position: _c.position.inMilliseconds / 1000,
      duration: _c.duration.inMilliseconds / 1000,
      hasNext: _c.canSkipNext,
      hasPrev: _c.queue.previous != null,
    );
  }

  void _handle(RemoteCommand c) {
    if (c.hasSeekTo()) {
      _c.seek(Duration(milliseconds: (c.seekTo * 1000).round()));
    } else if (c.hasSeekBy()) {
      _c.seekBy(Duration(milliseconds: (c.seekBy * 1000).round()));
    } else if (c.hasAction()) {
      switch (c.action) {
        case RemoteAction.REMOTE_PLAY:
          _c.resume();
        case RemoteAction.REMOTE_PAUSE:
          _c.pause();
        case RemoteAction.REMOTE_TOGGLE:
          _c.toggle();
        case RemoteAction.REMOTE_STOP:
          _c.stop();
        case RemoteAction.REMOTE_NEXT:
          _c.next();
        case RemoteAction.REMOTE_PREVIOUS:
          _c.previous();
        default:
          break;
      }
    }
  }
}
