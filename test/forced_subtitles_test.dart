import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/engine/media_track.dart';
import 'package:pileus/features/player/forced_subtitles.dart';

void main() {
  const ita = MediaTrack(id: 's1', label: 'Italiano', language: 'ita');
  const itaForced =
      MediaTrack(id: 's2', label: 'Italiano', language: 'ita', forced: true);
  const engForced =
      MediaTrack(id: 's3', label: 'ENG — Forced', language: 'eng');
  const audioEng = MediaTrack(id: 'a2', label: 'ENG', language: 'eng');

  test('language keys', () {
    expect(langKey('ita'), 'it');
    expect(langKey('it-IT'), 'it');
    expect(langKey('Italiano · AAC'), 'it');
    expect(langKey(''), '');
  });

  test('turns on the forced track of the language heard, once', () {
    final f = ForcedSubtitles();
    final d = f.decide(
        subs: [ita, itaForced, engForced],
        activeSub: null,
        activeAudio: null,
        sourceLabel: 'Italiano');
    expect(d?.track, itaForced);
    expect(
        f.decide(
            subs: [ita, itaForced, engForced],
            activeSub: itaForced,
            activeAudio: null,
            sourceLabel: 'Italiano'),
        isNull);
  });

  test('follows the audio, never over chosen subtitles', () {
    final f = ForcedSubtitles();
    expect(
        f.decide(
            subs: [ita, itaForced, engForced],
            activeSub: itaForced,
            activeAudio: audioEng,
            sourceLabel: 'Italiano')?.track,
        engForced);
    final g = ForcedSubtitles();
    expect(
        g.decide(
            subs: [ita, itaForced],
            activeSub: ita,
            activeAudio: null,
            sourceLabel: 'Italiano'),
        isNull);
    final u = ForcedSubtitles()..userPicked();
    expect(
        u.decide(
            subs: [itaForced],
            activeSub: null,
            activeAudio: null,
            sourceLabel: 'Italiano'),
        isNull);
  });
}
