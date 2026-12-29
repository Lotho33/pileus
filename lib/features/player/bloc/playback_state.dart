import 'package:equatable/equatable.dart';

import '../engine/stream_format.dart';

abstract class PlaybackState extends Equatable {
  const PlaybackState();
  @override
  List<Object?> get props => [];
}

class PlaybackInitial extends PlaybackState {
  const PlaybackInitial();
}

class FetchingStreams extends PlaybackState {
  const FetchingStreams();
}

class ResolvingMediaStream extends PlaybackState {
  const ResolvingMediaStream();
}

/// Intermediate update from the ResolveStream RPC while a stage of the
/// resolve is in progress (e.g. "trying another source…"). `status`
/// is "loading"|"success"|"error"|"warning" — the UI must only use it to
/// pick an icon/animation, never branch logic on `message`'s text. An
/// unrecognized status must be treated like "loading" (safe default).
class PlaybackResolveProgress extends PlaybackState {
  final String message;
  final String status;
  const PlaybackResolveProgress({required this.message, required this.status});
  @override
  List<Object?> get props => [message, status];
}

class PlaybackReady extends PlaybackState {
  final String resolvedUrl;
  final Map<String, String> httpHeaders;
  final Map<String, String> extra;

  /// The stream id this URL was resolved from (empty for a direct URL, e.g.
  /// an offline download). It's the per-source/per-language id GetStreams
  /// handed out — the screens use it as the Continue Watching playable id so
  /// a later resume re-resolves this exact source (and so this language)
  /// instead of the plugin's default for the bare episode id.
  final String streamId;

  /// Passed straight to PlayerEngine.open. [StreamFormat.auto] for anything
  /// resolved; a direct URL (offline download) carries its known format.
  final StreamFormat format;

  /// The label of [streamId], when the bloc chose it in place of the stored
  /// one ([ResumeOf]) — '' otherwise.
  final String sourceLabel;
  const PlaybackReady({
    required this.resolvedUrl,
    required this.httpHeaders,
    this.extra = const {},
    this.streamId = '',
    this.format = StreamFormat.auto,
    this.sourceLabel = '',
  });
  @override
  List<Object?> get props =>
      [resolvedUrl, httpHeaders, extra, streamId, format, sourceLabel];
}

class PlaybackRetrying extends PlaybackState {
  final int attempt;
  final int of;
  const PlaybackRetrying({required this.attempt, required this.of});
  @override
  List<Object?> get props => [attempt, of];
}

class PlaybackFailed extends PlaybackState {
  final String errorMessage;
  const PlaybackFailed(this.errorMessage);
  @override
  List<Object?> get props => [errorMessage];
}

/// ResolveStream refused with ABORTED (grpc_errors.dart's isPlayingElsewhere)
/// — this profile is already playing on another device. Deliberately
/// distinct from [PlaybackFailed]: the UI must offer "Guarda qui" (resolve
/// again with take_over = true, same [pluginId]/[streamId]/
/// [startPositionSec] this attempt already had) rather than the generic
/// "Riprova" a plain failure gets, which would just fail the same way again
/// without take_over.
class PlaybackPlayingElsewhere extends PlaybackState {
  final String message;
  final String pluginId;
  final String streamId;
  final double startPositionSec;
  const PlaybackPlayingElsewhere({
    required this.message,
    required this.pluginId,
    required this.streamId,
    this.startPositionSec = 0,
  });
  @override
  List<Object?> get props => [message, pluginId, streamId, startPositionSec];
}
