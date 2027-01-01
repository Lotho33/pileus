import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:just_audio/just_audio.dart' show ProcessingState;

import '../../core/utils/image_sizing.dart';
import '../../core/utils/perf_log.dart';
import 'audio_controller.dart';
import 'audio_downloads.dart';
import 'audio_track.dart';

/// The system's side of [AudioController]: lock screen, notification, media
/// keys and headset buttons. On Android it is also what keeps playback alive
/// with the screen off (the foreground service of src/mobile's manifest).
class AudioSessionHandler extends BaseAudioHandler with SeekHandler {
  AudioSessionHandler._(this._c);
  final AudioController _c;
  AudioTrack? _shown;
  Duration _shownDuration = Duration.zero;

  /// Started with the first song, not with the app. null when the system
  /// refuses: the audio plays anyway, without its controls.
  static Future<AudioSessionHandler?> start(AudioController c) async {
    try {
      return await AudioService.init(
        builder: () => AudioSessionHandler._(c),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'com.lotho33.pileus.audio',
          androidNotificationChannelName: 'Musica e podcast',
          androidNotificationIcon: 'drawable/ic_stat_audio',
          fastForwardInterval: _forward,
          rewindInterval: _back,
        ),
      );
    } catch (e) {
      perf('audio: no media session: $e');
      return null;
    }
  }

  /// The cover for the system: this device's copy when the song has one,
  /// which shows with no network too.
  @visibleForTesting
  static Uri? artOf(AudioTrack t) {
    final here = AudioDownloads.instance.coverFor(t);
    if (here != null) return Uri.file(here);
    return t.cover.isEmpty
        ? null
        : Uri.tryParse(posterSrc(t.cover, 720, proxy: true));
  }

  /// Has the cover of the next song at hand before its turn, as its audio
  /// is: the network may be gone by then.
  static Future<void> prepareArt(AudioTrack t) async {
    final uri = artOf(t);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return;
    try {
      await AudioService.cacheManager.getSingleFile('$uri');
    } catch (e) {
      perf('audio: cover not prepared: $e');
    }
  }

  static const _forward = Duration(seconds: 30);
  static const _back = Duration(seconds: 15);

  void sync() {
    final t = _c.track;
    if (t == null) {
      _shown = null;
      mediaItem.add(null);
      playbackState.add(PlaybackState());
      return;
    }
    final duration = _c.duration;
    if (t != _shown || duration != _shownDuration) {
      if (_shown?.isPodcast != t.isPodcast) {
        _c.configureSession(podcast: t.isPodcast);
      }
      _shown = t;
      _shownDuration = duration;
      mediaItem.add(MediaItem(
        id: '${t.pluginId}/${t.id}',
        title: t.title,
        artist: t.subtitle,
        // What a car shows under the title, with the artist.
        album: t.isPodcast
            ? t.subtitle
            : t.album.isEmpty
                ? null
                : t.album,
        duration: duration > Duration.zero ? duration : null,
        artUri: artOf(t),
      ));
    }
    // Not the plugin's own play: on Android the notification sends it as the
    // "mute" key, which Android 16 no longer passes to a media session. The
    // play/pause key gets through, and comes back as [click].
    final toggle = (_c.playing ? MediaControl.pause : MediaControl.play)
        .copyWith(action: MediaAction.playPause);
    playbackState.add(PlaybackState(
      controls: t.isPodcast
          ? [MediaControl.rewind, toggle, MediaControl.fastForward]
          : [MediaControl.skipToPrevious, toggle, MediaControl.skipToNext],
      androidCompactActionIndices: const [0, 1, 2],
      // Play and pause too: no button says them any more, and headsets and the
      // system's own player ask for those.
      systemActions: const {
        MediaAction.seek,
        MediaAction.play,
        MediaAction.pause,
      },
      processingState: switch (_c.processingState) {
        ProcessingState.idle => _c.error == null
            ? AudioProcessingState.ready
            : AudioProcessingState.error,
        ProcessingState.loading => AudioProcessingState.loading,
        ProcessingState.buffering => AudioProcessingState.buffering,
        ProcessingState.ready => AudioProcessingState.ready,
        ProcessingState.completed => AudioProcessingState.ready,
      },
      playing: _c.playing,
      updatePosition: _c.position,
      bufferedPosition: _c.buffered,
      speed: _c.speed,
      errorMessage: _c.error,
    ));
  }

  @override
  Future<void> play() async => _c.resume();
  @override
  Future<void> pause() async => _c.pause();
  @override
  Future<void> stop() async {
    await _c.stop();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) async => _c.seek(position);

  // Headphones have a "next" button and no "+30 s" one.
  @override
  Future<void> skipToNext() async =>
      _c.track?.isPodcast ?? false ? _c.seekBy(_forward) : _c.next();
  @override
  Future<void> skipToPrevious() async =>
      _c.track?.isPodcast ?? false ? _c.seekBy(-_back) : _c.previous();
  @override
  Future<void> fastForward() async => _c.seekBy(_forward);
  @override
  Future<void> rewind() async => _c.seekBy(-_back);

  /// The app swiped away: what plays goes on, what is paused is closed.
  @override
  Future<void> onTaskRemoved() async {
    if (!_c.playing) await stop();
  }
}
