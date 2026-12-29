import 'package:equatable/equatable.dart';

import '../engine/stream_format.dart';

/// The title a stored stream id (a Continue Watching row) belongs to: lets
/// the bloc find the title again when that id no longer resolves.
class ResumeOf extends Equatable {
  final String parentId; // '' for a movie
  final String title;
  final int seasonNumber;
  const ResumeOf({this.parentId = '', this.title = '', this.seasonNumber = 0});
  @override
  List<Object?> get props => [parentId, title, seasonNumber];
}

abstract class PlaybackEvent extends Equatable {
  const PlaybackEvent();
  @override
  List<Object?> get props => [];
}

class InitializeVideoEvent extends PlaybackEvent {
  final String pluginId;
  final String mediaId;
  final String preferredLabel;
  // Continue Watching resume point (seconds), 0 = from the start — carried
  // through to the SelectStreamEvent this internally dispatches once
  // GetStreams answers. See SelectStreamEvent.startPositionSec's own doc.
  final double startPositionSec;
  // See SelectStreamEvent.takeOver's own doc — carried through the same way
  // as startPositionSec, so "Riprendi qui" (mid-playback take-over, which
  // doesn't know the already-resolved stream_id the way "Guarda qui" does)
  // can just re-dispatch this like any other from-scratch retry.
  final bool takeOver;
  // The series [mediaId] belongs to, '' for a movie — its last-played
  // language is step 2 of the source choice (source_preference.dart).
  final String seriesId;
  const InitializeVideoEvent({
    required this.pluginId,
    required this.mediaId,
    this.preferredLabel = '',
    this.startPositionSec = 0,
    this.takeOver = false,
    this.seriesId = '',
  });
  @override
  List<Object?> get props =>
      [pluginId, mediaId, preferredLabel, startPositionSec, takeOver, seriesId];
}

class SelectStreamEvent extends PlaybackEvent {
  final String pluginId;
  final String streamId;
  // ResolveRequest.start_position_sec (mycelium-core contract, "Resume from
  // Continue Watching") — 0 = from the start / not applicable (live, or no
  // resume point). Lets the server pre-warm the segments around this point
  // instead of the first ones, so the player's own start-at-position (see
  // PlayerEngine.open's startPositionSec) is served from cache instead of
  // decoding segment 0 first. Purely a server-side hint: the client still
  // has to open the player at this position itself (see resolveStartPositionSec).
  final double startPositionSec;
  // ResolveRequest.take_over (contract, "One device playing per profile") —
  // true only for the explicit "Guarda qui"/"Riprendi qui" retry after an
  // ABORTED/playback_elsewhere signal (see PlaybackPlayingElsewhere and each
  // screen's own takeover overlay): moves the profile's single-device
  // playback lease to this device instead of failing again. Never set by
  // the normal resolve path.
  final bool takeOver;

  /// Set on a launch with a stored id — see [ResumeOf].
  final ResumeOf? resumeOf;

  /// Set by the bloc on the version it falls back to: its label, and the
  /// stored id it stands in for.
  final String sourceLabel;
  final String replaces;
  const SelectStreamEvent({
    required this.pluginId,
    required this.streamId,
    this.startPositionSec = 0,
    this.takeOver = false,
    this.resumeOf,
    this.sourceLabel = '',
    this.replaces = '',
  });
  @override
  List<Object?> get props => [
        pluginId,
        streamId,
        startPositionSec,
        takeOver,
        resumeOf,
        sourceLabel,
        replaces
      ];
}

/// Offline-downloads playback (see PlaybackArgs.directUrl's doc) — no
/// GetStreams/ResolveStream at all, just the already-known URL for a file
/// the server prepared. Goes straight to PlaybackReady, so every screen's
/// existing BlocConsumer listener (resume-seek, skip_times parsing off
/// `extra`, engine open, …) handles it identically to a real resolve.
class UseDirectUrlEvent extends PlaybackEvent {
  final String url;
  final Map<String, String> httpHeaders;

  /// What the URL is, when the caller knows (a download's container) —
  /// see PlaybackArgs.directUrlFormat.
  final StreamFormat format;
  const UseDirectUrlEvent({
    required this.url,
    this.httpHeaders = const {},
    this.format = StreamFormat.auto,
  });
  @override
  List<Object?> get props => [url, httpHeaders, format];
}
