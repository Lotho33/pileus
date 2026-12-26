// Forced subtitles: the track carrying only what the audio doesn't say in its
// own language (signs, a line in another language). It belongs to the audio
// being heard, so every player turns on the forced track of that language by
// itself — when the tracks become known and when the audio changes — unless
// the viewer has picked subtitles. Same rule as pileus-vega's forcedSubs.ts.

import 'engine/player_engine.dart';

const _keys = <String, String>{
  'it': 'it',
  'ita': 'it',
  'italian': 'it',
  'italiano': 'it',
  'en': 'en',
  'eng': 'en',
  'english': 'en',
  'inglese': 'en',
  'ja': 'ja',
  'jpn': 'ja',
  'jap': 'ja',
  'japanese': 'ja',
  'giapponese': 'ja',
  'es': 'es',
  'spa': 'es',
  'spanish': 'es',
  'spagnolo': 'es',
  'fr': 'fr',
  'fra': 'fr',
  'fre': 'fr',
  'french': 'fr',
  'francese': 'fr',
  'de': 'de',
  'deu': 'de',
  'ger': 'de',
  'german': 'de',
  'tedesco': 'de',
  'ko': 'ko',
  'kor': 'ko',
  'korean': 'ko',
  'coreano': 'ko',
  'pt': 'pt',
  'por': 'pt',
  'portuguese': 'pt',
  'portoghese': 'pt',
};

// Compiled once: langKey() runs on every engine tick, and building a RegExp
// costs more than the split itself.
final _langParts = RegExp(r'[-_\s·(—]');

/// "ita", "it-IT", "Italiano · AAC", "ITA — Forced" → "it"; '' when unknown.
String langKey(String lang) {
  final head = lang.toLowerCase().trim().split(_langParts).first;
  return _keys[head] ?? (head.length == 2 ? head : '');
}

final _forcedWord = RegExp(r'\b(forced|forzat[io])\b', caseSensitive: false);

bool isForcedTrack(MediaTrack t) => t.forced || _forcedWord.hasMatch(t.label);

final _forcedPrefix = RegExp(r'^forced[-_\s]*', caseSensitive: false);

/// The forced track for [audioLang] ("it", "ita", a label…), or null.
MediaTrack? forcedTrackFor(List<MediaTrack> subs, String audioLang) {
  final want = langKey(audioLang);
  if (want.isEmpty) return null;
  for (final t in subs) {
    if (!isForcedTrack(t)) continue;
    final k = langKey(t.language).isNotEmpty
        ? langKey(t.language)
        : langKey(t.label.replaceFirst(_forcedPrefix, ''));
    if (k == want) return t;
  }
  return null;
}

final _itaWord = RegExp(r'\bita', caseSensitive: false);

/// The language being heard: the active audio track's, else the source's
/// label ("Italiano").
String heardLanguage(MediaTrack? activeAudio, String sourceLabel) {
  if (activeAudio != null) {
    final k = langKey(activeAudio.language).isNotEmpty
        ? langKey(activeAudio.language)
        : langKey(activeAudio.label);
    if (k.isNotEmpty) return k;
  }
  final s = langKey(sourceLabel);
  if (s.isNotEmpty) return s;
  return _itaWord.hasMatch(sourceLabel) ? 'it' : '';
}

/// One per player. [apply] on every tick / track change: acts once per
/// language heard; [userPicked] stops it for the stream, [reset] re-arms it
/// for a new stream.
class ForcedSubtitles {
  String _heard = '';
  bool _user = false;

  void reset() {
    _heard = '';
    _user = false;
  }

  void userPicked() => _user = true;

  /// What to switch to: `(track: t)` turns `t` on, `(track: null)` turns
  /// subtitles off; null leaves them as they are.
  ({MediaTrack? track})? decide({
    required List<MediaTrack> subs,
    required MediaTrack? activeSub,
    required MediaTrack? activeAudio,
    required String sourceLabel,
  }) {
    if (_user || subs.isEmpty) return null;
    final heard = heardLanguage(activeAudio, sourceLabel);
    if (heard.isEmpty || heard == _heard) return null;
    _heard = heard;
    // Only over nothing or another forced track: never over subtitles that
    // are on for a reason.
    if (activeSub != null && !isForcedTrack(activeSub)) return null;
    final forced = forcedTrackFor(subs, heard);
    if (forced != null) {
      return activeSub?.id == forced.id ? null : (track: forced);
    }
    return activeSub != null ? (track: null) : null;
  }

  /// [decide] on a [PlayerEngine], switching it.
  void apply(PlayerEngine engine, String sourceLabel) {
    // The viewer chose subtitles: nothing is left to decide, and reading the
    // engine's track getters rebuilds its track lists (apply runs on every
    // tick, ~8-9/s on Android).
    if (_user) return;
    final d = decide(
      subs: engine.subtitleTracks,
      activeSub: engine.activeSubtitleTrack,
      activeAudio: engine.activeAudioTrack,
      sourceLabel: sourceLabel,
    );
    if (d != null) engine.selectSubtitleTrack(d.track);
  }
}
