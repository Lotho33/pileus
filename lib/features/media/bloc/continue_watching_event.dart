import 'dart:async';

import 'package:equatable/equatable.dart';

abstract class ContinueWatchingEvent extends Equatable {
  const ContinueWatchingEvent();
  @override
  List<Object?> get props => [];
}

class LoadContinueWatchingEvent extends ContinueWatchingEvent {
  const LoadContinueWatchingEvent();
}

class RemoveContinueWatchingEvent extends ContinueWatchingEvent {
  final String providerID;
  final String playableID;
  // Set by the card that asked: the bloc completes it with the repository's
  // answer (false on a dead session or a locked profile, where the removal
  // is refused and the card goes back), so it can confirm or deny.
  final Completer<bool>? outcome;
  const RemoveContinueWatchingEvent(this.providerID, this.playableID,
      {this.outcome});
  @override
  List<Object?> get props => [providerID, playableID];
}
