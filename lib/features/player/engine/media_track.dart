import 'package:flutter/foundation.dart';

/// One selectable playback track (audio language, subtitle language, video
/// quality). Backend-agnostic: [raw] holds the native handle the concrete
/// engine needs to actually switch to it.
@immutable
class MediaTrack {
  final String id;
  final String label;

  /// The "no subtitles" pseudo-track. Only ever set on subtitle entries.
  final bool isOff;
  final Object? raw;

  /// Language code as the stream gives it ("ita", "it-IT"), '' when unknown.
  final String language;

  /// A forced subtitle track: only what the audio doesn't translate
  /// (forced_subtitles.dart turns it on by itself).
  final bool forced;

  const MediaTrack({
    required this.id,
    required this.label,
    this.isOff = false,
    this.raw,
    this.language = '',
    this.forced = false,
  });

  @override
  bool operator ==(Object other) =>
      other is MediaTrack && other.id == id && other.isOff == isOff;

  @override
  int get hashCode => Object.hash(id, isOff);
}
