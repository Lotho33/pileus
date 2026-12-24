// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/audio_lang_pref.dart';
import 'package:pileus/features/player/cw_progress.dart';
import 'package:pileus/features/player/engine/player_engine.dart';
import 'package:pileus/features/player/forced_subtitles.dart';
import 'package:pileus/features/player/models/playback_args.dart';
import 'package:pileus/shared/player/playback_progress.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Audit finding #5: on Android the engine notifies ~8-9 times per second, and
// every tick re-read the track getters even when nothing can have changed
// anymore — each read rebuilds lists, MediaTrack objects and label strings in
// _ExoPlayerEngine. PlayerEngine only has a library-private constructor, so
// the double implements the interface and counts the reads.
class _CountingEngine implements PlayerEngine {
  _CountingEngine({
    this.audio = const [],
    this.activeAudio,
    this.subs = const [],
  });

  final List<MediaTrack> audio;
  final MediaTrack? activeAudio;
  final List<MediaTrack> subs;

  /// No test needs a subtitle already on; the getter still counts.
  MediaTrack? activeSub;

  int audioTrackReads = 0;
  int activeAudioReads = 0;
  int subtitleTrackReads = 0;
  int activeSubReads = 0;
  MediaTrack? selectedSub;

  /// What [ForcedSubtitles.apply] asks the engine for.
  int get forcedSubsReads =>
      subtitleTrackReads + activeSubReads + activeAudioReads;

  /// What the remembered audio language asks for.
  int get audioPrefReads => audioTrackReads + activeAudioReads;

  @override
  List<MediaTrack> get audioTracks {
    audioTrackReads++;
    return audio;
  }

  @override
  MediaTrack? get activeAudioTrack {
    activeAudioReads++;
    return activeAudio;
  }

  @override
  List<MediaTrack> get subtitleTracks {
    subtitleTrackReads++;
    return subs;
  }

  @override
  MediaTrack? get activeSubtitleTrack {
    activeSubReads++;
    return activeSub;
  }

  @override
  List<MediaTrack> get videoTracks => const [];
  @override
  MediaTrack? get activeVideoTrack => null;

  @override
  Future<void> selectSubtitleTrack(MediaTrack? track) async =>
      selectedSub = track;
  @override
  Future<void> selectAudioTrack(MediaTrack track) async {}
  @override
  Future<void> selectVideoTrack(MediaTrack track) async {}

  @override
  Future<void> initialize(PlayerSubtitleStyle subtitleStyle,
      {required bool isLive, required int bufferSeconds}) async {}
  @override
  Future<void> open(String url,
      {required Map<String, String> headers,
      Duration? startPosition,
      StreamFormat format = StreamFormat.auto}) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> playOrPause() async {}
  @override
  Future<void> seek(Duration to) async {}
  @override
  Future<void> setVolume(double percent) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> applySpeed() async {}
  @override
  Widget buildView() => const SizedBox.shrink();

  @override
  Duration position = Duration.zero;
  @override
  Duration duration = Duration.zero;
  @override
  bool playing = true;
  @override
  bool buffering = false;
  @override
  double bufferedPercent = 0;
  @override
  double volume = 100;
  @override
  double maxVolume = 100;
  @override
  double speed = 1;
  @override
  Size? videoSize = const Size(1280, 720);
  @override
  void Function(String)? onError;
  @override
  VoidCallback? onVideoFrozen;

  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();
  @override
  Stream<Duration> get durationStream => const Stream<Duration>.empty();
  @override
  Stream<bool> get playingStream => const Stream<bool>.empty();

  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
  @override
  void notifyListeners() {}
  @override
  bool get hasListeners => false;
  @override
  void dispose() {}
}

/// Nothing is written in these tests; the repository only has to exist, so
/// the tracker never falls back to `getIt<MediaRepository>()`.
class _Repo extends MediaRepository {
  _Repo(SharedPreferences prefs) : super(prefs, AuthInterceptor());
}

const _ita = MediaTrack(id: 'a-ita', label: 'ITA · Italiano', language: 'ita');
const _jpn = MediaTrack(id: 'a-jpn', label: 'JPN · Japanese', language: 'jpn');
const _subIta = MediaTrack(id: 's-ita', label: 'Italiano', language: 'ita');
const _subItaForced = MediaTrack(
    id: 's-ita-forced',
    label: 'Italiano — Forced',
    language: 'ita',
    forced: true);

const _movie =
    CwSnapshot(pluginId: 'p', cwId: 'film', parentId: '', title: 'Film');
const _duration = Duration(seconds: 100);

PlaybackProgress progress() => PlaybackProgress(
      args: const PlaybackArgs(
        isAudio: false,
        isLive: false,
        epPluginId: 'p',
        livePluginId: '',
        liveMediaId: '',
      ),
      mediaId: 'm',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
    getIt.registerSingleton<AuthInterceptor>(AuthInterceptor());
  });

  tearDown(() => getIt.reset());

  group('ForcedSubtitles.apply', () {
    test('asks the engine nothing once the viewer picked subtitles', () {
      final e = _CountingEngine(subs: const [_subIta, _subItaForced]);
      final f = ForcedSubtitles()..userPicked();
      for (var i = 0; i < 50; i++) {
        f.apply(e, 'Italiano');
      }
      expect(e.forcedSubsReads, 0,
          reason: 'nothing left to decide: 50 ticks must not touch the engine');
      expect(e.selectedSub, isNull);
    });

    test('still turns on the forced track of the language heard', () {
      final e = _CountingEngine(
          subs: const [_subIta, _subItaForced], activeAudio: _ita);
      ForcedSubtitles().apply(e, 'Italiano');
      expect(e.selectedSub?.id, _subItaForced.id);
    });
  });

  group('remembered audio language', () {
    test('isDone says whether pick() can still act', () {
      final p = AudioLangPref(() => (pluginId: 'p', seriesId: ''));
      expect(p.isDone, isFalse);
      expect(p.pick(const [_ita, _jpn], _ita), isNull); // no profile: anchor
      expect(p.isDone, isTrue);
    });

    test('maybeApplyAudioPref stops reading the tracks once applied', () {
      final e = _CountingEngine(audio: const [_ita, _jpn], activeAudio: _ita);
      // Forced subtitles out of the way, so every read left is the audio
      // preference's own (they keep reading the engine to follow the audio).
      final pp = progress()..subtitlesPicked();
      pp.maybeApplyAudioPref(e); // tracks known a beat after playback starts
      expect(e.audioPrefReads, greaterThan(0));
      final afterFirst = e.audioPrefReads;
      for (var i = 0; i < 50; i++) {
        pp.maybeApplyAudioPref(e);
      }
      expect(e.audioPrefReads, afterFirst,
          reason: 'one-shot per stream: later ticks must not re-read them');
    });
  });

  group('ContinueWatchingTracker.maybeClear', () {
    test('builds no snapshot below the roll-forward threshold', () {
      var snapshots = 0;
      final t = ContinueWatchingTracker(
        snapshot: () {
          snapshots++;
          return _movie;
        },
        isLive: false,
        // Never written to here (a movie under the thresholds): passed only so
        // the tracker's repository lookup cannot stand in for the assertion.
        repo: _Repo(getIt<SharedPreferences>()),
      );
      for (var s = 1; s < 90; s += 3) {
        t.maybeClear(position: Duration(seconds: s), duration: _duration);
      }
      expect(snapshots, 0,
          reason: '30 ticks under 90% can neither roll forward nor drop');
      t.maybeClear(position: const Duration(seconds: 90), duration: _duration);
      expect(snapshots, 1, reason: 'at the threshold the snapshot is needed');
    });
  });
}
